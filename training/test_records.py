import json
import tempfile
import unittest
from pathlib import Path

from pydantic import ValidationError
from records import Sample, read_rows, read_samples, write_samples

FEN = "4k3/8/8/8/8/8/8/R3K3 w - - 0 1"
ROW = {
    "game": "abcdefgh",
    "fen": FEN,
    "split": "train",
    "cp": -23,
    "depth": 9,
    "nodes": 5001,
    "bestmove": "a1a8",
    "classical_cp": 12.5,
}


class RecordsTest(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "data"

    def test_labels_become_typed_rows(self) -> None:
        self.path.write_text(json.dumps(ROW) + "\n")
        [row] = read_rows(self.path)
        self.assertEqual((row.fen, row.cp, row.classical_cp), (FEN, -23, 12.5))

    def test_malformed_labels_are_rejected(self) -> None:
        missing = {key: value for key, value in ROW.items() if key != "cp"}
        changes = ({"cp": "5"}, {"split": "holdout"}, {"note": "x"})
        for bad in (missing, *(ROW | change for change in changes)):
            self.path.write_text(json.dumps(bad) + "\n")
            with self.subTest(bad), self.assertRaises(ValidationError):
                list(read_rows(self.path))

    def test_samples_survive_a_round_trip(self) -> None:
        samples = [Sample(fen=FEN, score=-7), Sample(fen=FEN, score=300)]
        write_samples(self.path, samples)
        self.assertEqual(read_samples(self.path), samples)
        with self.assertRaises(FileExistsError):
            write_samples(self.path, samples)

    def test_malformed_samples_are_rejected(self) -> None:
        for line in (FEN, f"{FEN}\t1.5", f"{FEN}\t1\t2"):
            with self.subTest(line), self.assertRaises(ValueError):
                Sample.parse(line)


if __name__ == "__main__":
    unittest.main()
