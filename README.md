# raytracing-roc

Ray tracing in a weekend in [Roc](https://www.roc-lang.org/) 0.1.0, ported from
[raytracing-c](https://github.com/aguspiza/raytracing-c), on the
[basic-cli](https://github.com/roc-lang/basic-cli) 0.28.1 platform. It writes the
same `ray.tga`, byte for byte, as the C, Nim (branch `optimized`), Goose, Bend,
[Valk](https://github.com/aguspiza/raytracing-valk),
[Rust](https://github.com/aguspiza/raytracing-rust) and
[Zig](https://github.com/aguspiza/raytracing-zig) ports.

Written blind, without a local Roc compiler: GitHub Actions installs Roc 0.1.0
(the release tarball, checked against the sha256 in Roc's installer), builds,
checks the sha256 of `ray.tga` (`test.sh`) and benchmarks against C on the same
runner (`bench.sh`). The names of builtins came from Roc's own `Builtin.roc` at
the 0.1.0 tag and basic-cli's examples. It compiled on the first push.

```
roc build main.roc          # optimized for speed by default -> ./main
./main [samples] [--threads n]
./main trace x y            # one pixel's first sample, as bit patterns
./test.sh                   # ray.tga byte-identical at 1 spp and 4 spp
./bench.sh                  # against ../raytracing-c, on this machine
```

## Same image as C

Everything is `F32`, operation by operation as in `main.c`, with every function
annotated so that no literal defaults to `Dec`. The first build wrote an image
742 of 720,000 pixels away from C's (0.1%), so it took two more steps:

- **Not fused multiply-adds**: the CI compared the image with C built with
  `-ffp-contract=fast`, which was further away (2,921 pixels), and the Roc
  binary has no FMA instructions.
- **Not `pow`**: raising in `F64` instead of `F32.pow` changed nothing.
- **`tan`**: `tools/trace.c` (raytracing-c's `main.c` included as it is) and
  `./main trace 721 598` print the same pixel's path as bit patterns. Every
  constant matched, but the field-of-view tangent did not: Roc's `F32.tan`
  (its own binary32 code, not libm) returns `1043631889`, and glibc's `tanf`,
  which is correctly rounded, returns `1043631888`. One bit in the camera moved
  the rays enough to flip a few hits and glass choices. `tan32` takes the
  tangent in `F64` and rounds once, which gives glibc's value, and the image
  became identical.

`F32.pow` (fdlibm's) gives glibc's `powf` result on every input this scene
uses.

## Layout

- **Scene**: a `List` of sphere records, built with `List.append`.
- **Hit test**: one pass over the list with a `for` loop and `var` state, the
  same arithmetic per sphere as C's two passes.
- **A bounce**: `scatter` returns a record (next ray, colour so far, generator
  state, whether the ray died), and `color` loops with `while` and `return`.
- **Output**: the rows are computed bottom up, straight into the TGA's byte
  order, appended to one `List(U8)` that `Path.write_bytes!` writes.
- **One thread**: Roc 0.1.0 has no concurrency, so `--threads` is accepted and
  ignored.

## Timing

GitHub Actions `ubuntu-latest` (AMD EPYC, 4 threads), Roc 0.1.0 `roc build`
(optimized for speed), against raytracing-c with gcc `-O3 -march=native
-fopenmp` built and run on the same runner. Median of 3 runs. The last row is
16 samples per pixel instead of the other ports' 64, because Roc renders on one
thread.

| Run | C | Roc | Roc vs C |
| --- | --- | --- | --- |
| 4 spp, 1 thread | 1.74 s | 4.15 s | 2.4× |
| 4 spp, 4 threads (Roc: 1) | 0.69 s | 4.09 s | 5.9× |
| 16 spp, 4 threads (Roc: 1) | 2.67 s | 16.21 s | 6.1× |
| Peak RAM | 6.3-6.6 MB | 16.2-17.5 MB | |
| Binary, stripped | 22 KB | 2,352 KB | |

On one thread Roc is 2.4 times slower than C. It runs the hit test one sphere
at a time over a list of records, where gcc runs 8 at a time over flat arrays.
The rest of the gap with more threads is the missing concurrency. The binary
includes the basic-cli platform's host, which is most of its size.
