use bullet_lib::{
    game::{
        formats::{
            bulletformat::ChessBoard,
            sfbinpack::{ChunkReader, chess::position::Position, read_chunk_into},
        },
        inputs::Chess768,
        outputs::OutputBuckets,
    },
    nn::optimiser::AdamW,
    trainer::{
        save::SavedFormat,
        schedule::{TrainingSchedule, TrainingSteps, lr, wdl},
        settings::LocalSettings,
    },
    value::{
        ValueTrainerBuilder,
        loader::sfbinpack::{Color, MoveType, PieceType, SfBinpackLoader, TrainingDataEntry},
    },
};
use std::{
    collections::HashSet,
    error::Error,
    fs::File,
    io::{BufRead, BufReader, BufWriter, Write},
    path::Path,
    sync::Arc,
};

type Result<T> = std::result::Result<T, Box<dyn Error>>;

#[derive(Default, Clone, Copy)]
struct Phase;

impl OutputBuckets<ChessBoard> for Phase {
    const BUCKETS: usize = 8;

    fn bucket(&self, pos: &ChessBoard) -> u8 {
        ((pos.occ().count_ones().saturating_sub(6) * 8) / 27) as u8
    }
}

fn quiet(entry: &TrainingDataEntry) -> bool {
    let pos = &entry.pos;
    let mv = entry.mv;
    entry.ply >= 16
        && entry.score.unsigned_abs() <= 10_000
        && (6..=32).contains(&pos.occupied().bits().count_ones())
        && !pos.is_checked(pos.side_to_move())
        && match mv.mtype() {
            MoveType::Castle => true,
            MoveType::Normal => {
                pos.piece_at(mv.to()).piece_type() == PieceType::None
                    && !(mv.to() == pos.ep_square()
                        && pos.piece_at(mv.from()).piece_type() == PieceType::Pawn)
            }
            MoveType::Promotion | MoveType::EnPassant => false,
        }
}

fn placement_key(pos: &Position) -> u64 {
    let side = pos.side_to_move();
    let relative = |bits: u64| {
        if side == Color::Black {
            bits.swap_bytes()
        } else {
            bits
        }
    };
    let mut key = relative(pos.pieces_bb(side).bits());
    for piece in [
        PieceType::Pawn,
        PieceType::Knight,
        PieceType::Bishop,
        PieceType::Rook,
        PieceType::Queen,
        PieceType::King,
    ] {
        key = key.rotate_left(21).wrapping_mul(0x9e3779b97f4a7c15)
            ^ relative(pos.pieces_bb_type(piece).bits());
    }
    key
}

fn reserve(directory: &Path, binpack: &str) -> Result<()> {
    let mut stream = BufReader::new(File::open(binpack)?);
    let mut chunk = Vec::new();
    let mut file = BufWriter::new(File::create_new(directory.join("engine.tsv"))?);
    let mut unique = HashSet::new();
    for _ in 0..3 {
        if !read_chunk_into(&mut stream, &mut chunk)? {
            return Err("expected at least three binpack chunks".into());
        }
        let mut reader = ChunkReader::default();
        while reader.has_next(&chunk) {
            let entry = reader.next(&chunk);
            if quiet(&entry) && unique.insert(placement_key(&entry.pos)) {
                let fen = entry.pos.fen().map_err(|_| "invalid binpack position")?;
                writeln!(file, "{fen}\t{}", entry.score)?;
            }
        }
    }
    file.flush()?;
    println!("Reserved {} positions", unique.len());
    Ok(())
}

fn exclusions(directory: &Path) -> Result<HashSet<u64>> {
    let mut protected = HashSet::new();
    for split in ["validation", "test", "bots", "engine"] {
        let file = File::open(directory.join(format!("{split}.tsv")))?;
        for line in BufReader::new(file).lines() {
            let line = line?;
            let (fen, _) = line.split_once('\t').ok_or("expected FEN and score")?;
            let pos = Position::from_fen(fen).map_err(|_| format!("invalid FEN: {fen}"))?;
            protected.insert(placement_key(&pos));
        }
    }
    println!("Protected {} positions", protected.len());
    Ok(protected)
}

fn main() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let (command, directory, source, width) = match args.as_slice() {
        [cmd, dir, data] if cmd == "reserve" => return reserve(Path::new(dir), data),
        [cmd, dir, source, width] if cmd == "train" || cmd == "verify" => {
            (cmd, Path::new(dir), source, width.parse::<usize>()?)
        }
        _ => return Err(
            "expected reserve DIR BINPACK, train DIR BINPACK WIDTH or verify DIR CHECKPOINT WIDTH"
                .into(),
        ),
    };
    let end_superbatch = match width {
        128 => 24,
        256 | 512 => 96,
        _ => return Err("expected width 128, 256 or 512".into()),
    };
    let mut trainer = ValueTrainerBuilder::default()
        .dual_perspective()
        .optimiser(AdamW)
        .inputs(Chess768)
        .output_buckets(Phase)
        .seed(126)
        .save_format(&[
            SavedFormat::id("l0w"),
            SavedFormat::id("l0b"),
            SavedFormat::id("l1w"),
            SavedFormat::id("l1b"),
        ])
        .loss_fn(|output, target| output.sigmoid().squared_error(target))
        .build(|builder, stm, ntm, bucket| {
            let l0 = builder.new_affine("l0", 768, width);
            let l1 = builder.new_affine("l1", 2 * width, 8);
            let hidden = l0.forward(stm).screlu().concat(l0.forward(ntm).screlu());
            l1.forward(hidden).select(bucket)
        });

    if command == "verify" {
        trainer.load_from_checkpoint(source);
        let file = File::open(directory.join("validation.tsv"))?;
        let mut scores = BufWriter::new(File::create(Path::new(source).join("scores"))?);
        for line in BufReader::new(file).lines().take(2048) {
            let line = line?;
            let (fen, _) = line.split_once('\t').ok_or("expected FEN and score")?;
            writeln!(scores, "{}", trainer.eval(fen))?;
        }
        scores.flush()?;
        return Ok(());
    }

    let protected = Arc::new(exclusions(directory)?);
    let loader = SfBinpackLoader::new(source, 192, 3, move |entry| {
        quiet(entry) && !protected.contains(&placement_key(&entry.pos))
    });
    let schedule = TrainingSchedule {
        net_id: format!("test80-w{width}"),
        eval_scale: 400.0,
        steps: TrainingSteps {
            batch_size: 8192,
            batches_per_superbatch: 6104,
            start_superbatch: 1,
            end_superbatch,
        },
        wdl_scheduler: wdl::ConstantWDL { value: 0.0 },
        lr_scheduler: lr::CosineDecayLR {
            initial_lr: 0.0015,
            final_lr: 0.00006,
            final_superbatch: end_superbatch,
        },
        save_rate: 2,
    };
    let output = directory.join("checkpoints");
    let settings = LocalSettings {
        threads: 1,
        test_set: None,
        output_directory: output.to_str().ok_or("invalid output path")?,
        batch_queue_size: 8,
    };
    trainer.run(&schedule, &settings, &loader);
    Ok(())
}
