# Profiles for the release builds

The release workflow (`.github/workflows/windows-toolchain-release.yml`) builds clang and lld with PGO from these
indexed profiles (`LLVM_PROFDATA_FILE`), so a release runs one build stage and no training. They are stored
xz-compressed (68 MB and 53 MB as profiles); the workflow decompresses them.

| File | Toolchain | Trained on |
|---|---|---|
| `windows-x86_64.profdata.xz` | the Windows job (clang-cl, lld-link, llvm-lib) | MaiCord's Windows client (clang for x86-64, lld-link's full-LTO link), its Linux client cross-built on Windows (clang for x86-64 Linux, ld.lld's LTO link) and its Android image (clang -Oz for arm64, ld.lld) |
| `linux-x86_64.profdata.xz` | the Linux job (clang, ld.lld, llvm-ar) | MaiCord's Linux client built on Linux (`tools/build.sh`: clang and ld.lld's LTO link) |

Both come from the source of the release (toolchain/wave25-rc 681fc14547) and MaiCord at cf4a68841, with each LTO link
on 8 code generation threads (`/opt:lldltocgthreads=8`, `--lto-cg-threads=8`), as MaiCord's pin of this release links.
A training with serial links gave the same option-off links and 0-4% slower 8-thread links. The profiles are not
sparse: a function the training never ran has a count of zero, so the compiler optimizes it for size as cold code. The
toolchain is then smaller than one built without PGO, and the paths MaiCord's builds run keep the speed.

lld ends a link with TerminateProcess (Linux: `_exit`), which skips the profile runtime's exit hook: without
`LLD_IN_TEST=1` in the training's environment, lld writes no profile, and the link is trained only through the code
it shares with clang's compiles (so it was until toolchain-2026.12.10). `LLD_IN_TEST=1` runs the link once and returns
from main; the output is the same.

The training must compile LLVM as the release job does, in two ways:
- The same C++ library headers, since their inline code is part of the control flow that PGO hashes: on Windows,
  MSVC 14.52 (`vcvars64.bat -vcvars_ver=14.52`, as the job on windows-2025 pins it); on Linux, a libstdc++ as the
  ubuntu runner's (the Linux profile here: Ubuntu under WSL). Another toolset drops the profile of hundreds of
  functions (303 with MSVC 14.44: "function control flow change detected (hash mismatch)").
- The same source path: the job's checkout, `D:\a\llvm-pe\llvm-pe` on Windows and `/home/runner/work/llvm-pe/llvm-pe`
  on Linux. The record of a function with internal linkage starts with its source file's path (`<path>;<name>`), and
  on Windows the name of every function in an anonymous namespace has a hash of that path (`?A0x<hash>@`). A profile
  from another path has no record for these functions, and the compiler gives no warning by default: the Windows
  profile trained in D:\llvm-tc\w19 lost about a third of the gain this way.

The release's Build step counts both kinds ("hash mismatches", and "missing" from `-pgo-warn-missing-function`) and
warns when the mismatches pass 20. "Missing" is about 55,000 even with a matching profile: the functions of the
tools that the training does not run (TableGen and the libraries only they link). Compare it with the previous
release.

A function whose code changed since the training also loses its profile (a hash mismatch). A month of upstream
changes (6,192 commits) left about half of the gain. Train again with each rebase onto upstream, or when the count
grows. To train:

1. Check out the fork at the job's path and build the release configuration there with the job's bootstrap,
   `LLVM_BUILD_INSTRUMENTED=IR`, `LLVM_PROFILE_DATA_DIR` and without LTO, in the toolset environment above, with
   `-fprofile-update=atomic` in the C and C++ flags (a link with parallel machine code generation runs the passes on
   several threads; plain counters lose counts). The bootstrap needs compiler-rt's profile runtime in its resource
   directory (`clang_rt.profile.lib`, `libclang_rt.profile.a`) for the link.
2. Build MaiCord with that toolchain in a directory named `toolchain-<pinned tag>/bin` (the build tool gives the
   fork's options only to a toolchain under that name), clean, for each system above, with `LLD_IN_TEST=1` in the
   environment.
3. `llvm-profdata merge -o <file> <dir>/*.profraw`, then `xz -9e <file>`.
