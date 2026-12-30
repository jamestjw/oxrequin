import io
import json
import tempfile
import unittest
from dataclasses import asdict
from pathlib import Path
from unittest.mock import Mock

import chess
import chess.engine
from label import add_classical, candidates, label, material_gap
from records import Candidate, Scored, placement


class LabelTest(unittest.TestCase):
    def test_deduplicate_views_and_ignore_castling_and_clocks(self) -> None:
        board = chess.Board()
        other = board.mirror()
        other.castling_rights = 0
        other.halfmove_clock = 5
        self.assertEqual(placement(board.fen()), placement(other.fen()))
        other.remove_piece_at(chess.A7)
        self.assertNotEqual(placement(board.fen()), placement(other.fen()))

    def test_each_game_stays_in_one_split(self) -> None:
        game = """[Site "https://lichess.org/abcdefgh"]

1. a3 a6 2. b3 b6 3. c3 c6 4. d3 d6 5. e3 e6 6. f3 f6 7. g3 g6 8. h3 h6 9. a4 a5 10. b4 b5 *

"""
        rows = list(candidates(io.StringIO(game * 2), seed=126))
        self.assertEqual(len(rows), 4)
        self.assertEqual(len({row.split for row in rows}), 1)
        self.assertEqual({row.game for row in rows}, {"abcdefgh"})
        with tempfile.TemporaryDirectory() as directory:
            prior = Path(directory) / "prior.jsonl"
            label = {"cp": 1, "depth": 1, "nodes": 1, "bestmove": "a2a3"}
            saved = asdict(rows[0]) | label | {"classical_cp": 0.5}
            prior.write_text(json.dumps(saved) + "\n")
            self.assertFalse(list(candidates(io.StringIO(game), 126, previous=prior)))
            other = game.replace("abcdefgh", "other")
            fresh = list(candidates(io.StringIO(other), 126, previous=prior))
            self.assertEqual(len(fresh), 3)
            self.assertNotIn(rows[0].fen, [row.fen for row in fresh])

    def test_material_imbalance_treats_colors_equally(self) -> None:
        board = chess.Board()
        self.assertEqual(material_gap(board), 0)
        board.remove_piece_at(chess.A1)
        board.remove_piece_at(chess.B8)
        self.assertEqual(material_gap(board), 2)
        self.assertEqual(material_gap(board.mirror()), 2)

    def test_extra_end_plies_only_in_training_games(self) -> None:
        moves = (
            "1. a3 a6 2. b3 b6 3. c3 c6 4. d3 d6 5. e3 e6 6. f3 f6 7. g3 g6 8. h3 h6 "
            "9. a4 a5 10. b4 b5 11. c4 c5 12. d4 d5 13. e4 e5 14. f4 f5 15. g4 g5 16. h4 h5 *"
        )
        for game_id, split_name in [
            ("0", "train"),
            ("18", "validation"),
            ("20", "test"),
        ]:
            game = f'[Site "https://lichess.org/{game_id}"]\n\n{moves}\n\n'
            rows = list(candidates(io.StringIO(game), 126, balanced=True))
            self.assertEqual({row.split for row in rows}, {split_name})
            plies = {chess.Board(row.fen).ply() for row in rows}
            if split_name == "train":
                self.assertTrue(set(range(24, 32)) <= plies)
                self.assertGreaterEqual(len(plies), 12)
            else:
                self.assertEqual(len(plies), 8)

    def test_keep_side_to_move_cp_and_reject_bounds_mates_and_tactics(self) -> None:
        fen = "4k3/8/8/8/4p3/3P4/8/4K3 b - - 0 1"
        candidate = Candidate(game="a", fen=fen, split="train")
        engine = Mock()
        info = {
            "score": chess.engine.PovScore(chess.engine.Cp(-23), chess.BLACK),
            "pv": [chess.Move.from_uci("e4e3")],
            "nodes": 5002,
            "depth": 10,
        }
        engine.analyse.return_value = info
        score = label(engine, candidate, 5000)
        assert score
        self.assertEqual(score.cp, -23)
        changes: list[dict[str, object]] = [
            {"upperbound": True},
            {"lowerbound": True},
            {"pv": []},
            {"pv": [chess.Move.from_uci("e4d3")]},
            {"score": chess.engine.PovScore(chess.engine.Mate(3), chess.BLACK)},
        ]
        for change in changes:
            engine.analyse.return_value = info | change
            self.assertIsNone(label(engine, candidate, 5000))

    def test_classical_scores_are_added_in_order(self) -> None:
        scored = [
            Scored(
                game="a",
                fen=f"{board} w - - 0 1",
                split="test",
                cp=cp,
                depth=9,
                nodes=5000,
                bestmove="e1d1",
            )
            for cp, board in enumerate(("4k3/8/8/8/8/8/8/R3K3", "4k3/8/8/8/8/8/8/4K2R"))
        ]
        with tempfile.TemporaryDirectory() as directory:
            engine = Path(directory) / "engine"
            engine.write_text("#!/bin/sh\nwhile read -r fen; do echo ${#fen}.5; done\n")
            engine.chmod(0o755)
            rows = add_classical(engine, scored)
        self.assertEqual([row.fen for row in rows], [row.fen for row in scored])
        self.assertEqual([row.cp for row in rows], [0, 1])
        self.assertEqual(
            [row.classical_cp for row in rows], [len(row.fen) + 0.5 for row in scored]
        )
