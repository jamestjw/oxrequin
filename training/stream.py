from collections import deque
from collections.abc import Generator, Iterator
from concurrent.futures import Future, ThreadPoolExecutor
from itertools import batched
from pathlib import Path

import numpy as np
from binpack import Chunk, Samples, chunk_index, decode, read_chunk
from numpy.typing import NDArray


def shuffled_pools(
    chunks: list[Chunk], size: int, seed: int
) -> Iterator[tuple[Chunk, ...]]:
    rng = np.random.default_rng(seed)
    while True:
        order: list[int] = rng.permutation(len(chunks)).tolist()
        yield from batched((chunks[i] for i in order), size)


def decode_pool(
    path: Path, chunks: tuple[Chunk, ...], protected: NDArray[np.uint64]
) -> Samples:
    parts = [decode(read_chunk(path, chunk)) for chunk in chunks]
    keys = np.concatenate([part.keys for part in parts])
    allowed = np.isin(keys, protected, invert=True)
    return Samples(
        pieces=np.concatenate([part.pieces for part in parts])[allowed],
        scores=np.concatenate([part.scores for part in parts])[allowed],
        keys=keys[allowed],
    )


def stream(
    path: Path,
    protected: NDArray[np.uint64],
    *,
    seed: int,
    pool_chunks: int,
    threads: int,
) -> Generator[Samples, None, None]:
    pools = shuffled_pools(chunk_index(path), pool_chunks, seed)
    with ThreadPoolExecutor(threads) as executor:
        pending: deque[Future[Samples]] = deque()
        while True:
            while len(pending) <= threads:
                pending.append(
                    executor.submit(decode_pool, path, next(pools), protected)
                )
            yield pending.popleft().result()
