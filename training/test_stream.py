import random
import tempfile
import unittest
from collections import Counter
from collections.abc import Sequence
from itertools import islice
from pathlib import Path

import numpy as np
from binpack import chunk_index, decode, read_chunk
from network import features
from numpy.typing import NDArray
from prepare_test80 import reserve
from stream import stream
from test_binpack import encode_chain, encode_file, random_game
from train_test80 import HELD_OUT, protected_keys


class StreamTest(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)
        self.binpack = self.directory / "test.binpack"
        rng = random.Random(126)
        games = [encode_chain(random_game(rng, limit=60), 0) for _ in range(12)]
        self.binpack.write_bytes(encode_file(games[:2] + games))
        self.keys: list[list[int]] = [
            decode(read_chunk(self.binpack, chunk)).keys.tolist()
            for chunk in chunk_index(self.binpack)
        ]

    def pools(
        self,
        count: int,
        *,
        protected: Sequence[int] | NDArray[np.uint64] = (),
        seed: int = 126,
    ) -> list[list[int]]:
        source = stream(
            self.binpack,
            np.array(protected, dtype=np.uint64),
            seed=seed,
            pool_chunks=4,
            threads=3,
        )
        self.addCleanup(source.close)
        return [pool.keys.tolist() for pool in islice(source, count)]

    def test_each_pass_visits_every_chunk_once_in_a_new_order(self):
        pools = self.pools(8)
        once = Counter(key for chunk in self.keys for key in chunk)
        for half in (pools[:4], pools[4:]):
            self.assertEqual(Counter(key for pool in half for key in pool), once)
        self.assertNotEqual(pools[:4], pools[4:])

    def test_seed_determines_the_sequence(self):
        self.assertEqual(self.pools(6), self.pools(6))
        self.assertNotEqual(self.pools(6), self.pools(6, seed=1))

    def test_reserved_positions_never_reach_training(self):
        for split in set(HELD_OUT) - {"engine"}:
            (self.directory / f"{split}.tsv").touch()
        reserve(self.binpack, self.directory)
        rows = [
            line.split("\t")
            for line in (self.directory / "engine.tsv").read_text().splitlines()
        ]
        expected: dict[tuple[int, ...], int] = {}
        for chunk in chunk_index(self.binpack)[:3]:
            samples = decode(read_chunk(self.binpack, chunk))
            for pieces, score in zip(samples.pieces, samples.scores, strict=True):
                expected.setdefault(tuple(sorted(pieces.tolist())), int(score))
        self.assertLess(len(rows), sum(map(len, self.keys[:3])))
        self.assertEqual(
            [(sorted(features(fen)), int(score)) for fen, score in rows],
            [
                ([piece for piece in pieces if piece < 768], score)
                for pieces, score in expected.items()
            ],
        )

        protected = protected_keys(self.directory)
        self.assertEqual(set(protected.tolist()), set().union(*self.keys[:3]))
        streamed = {key for pool in self.pools(4, protected=protected) for key in pool}
        self.assertEqual(streamed, set().union(*self.keys) - set(protected.tolist()))
