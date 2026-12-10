# Profiles for the release builds

The release workflow (`.github/workflows/windows-toolchain-release.yml`) builds clang and lld with PGO from these
indexed profiles (`LLVM_PROFDATA_FILE`), so a release runs one build stage and no training. They are stored
xz-compressed (64 MB and 48 MB as profiles); the workflow decompresses them.

| File | Toolchain | Trained on |
|---|---|---|
| `windows-x86_64.profdata.xz` | the Windows job (clang-cl, lld-link, llvm-lib) | MaiCord's Windows client (clang for x86-64, lld-link's full-LTO link), its Linux client cross-built on Windows (clang for x86-64 Linux, ld.lld's LTO link) and its Android image (clang -Oz for arm64, ld.lld) |
| `linux-x86_64.profdata.xz` | the Linux job (clang, ld.lld, llvm-ar) | MaiCord's Linux client built on Linux (`tools/build.sh`: clang and ld.lld's LTO link), and its link once more |

Both come from the source of toolchain-2026.12.09.1 (8473b9617) and MaiCord's build tool at 011cbf1b8. They are not
sparse: a function the training never ran has a count of zero, so the compiler optimizes it for size as cold code.
The toolchain is then smaller than one built without PGO, and the paths MaiCord's builds run keep the speed.

The training must compile LLVM as the release job does: the same C++ library headers (MSVC's on Windows, libstdc++ on
Linux), since their inline code is part of the control flow that PGO hashes. The Windows profile here comes from
MSVC 14.52 headers, while the windows-2022 runner has 14.44: 303 functions lose their profile there. The Linux one
comes from the runner itself (1 function). The release's Build step counts these functions and warns above 20.

A function whose code changed since the training has a profile that no longer matches: clang drops it with a
`function control flow change detected (hash mismatch)` warning and compiles that function without PGO. Train again
when the release's link time drifts back toward the build without profiles, or when that count grows. To train:

1. Build the release configuration with the job's bootstrap, `LLVM_BUILD_INSTRUMENTED=IR`, `LLVM_PROFILE_DATA_DIR`
   and without LTO. The bootstrap needs compiler-rt's profile runtime in its resource directory
   (`clang_rt.profile.lib`, `libclang_rt.profile.a`) for the link.
2. Build MaiCord with that toolchain in a directory named `toolchain-<pinned tag>/bin` (the build tool gives the
   fork's options only to a toolchain under that name), clean, for each system above.
3. `llvm-profdata merge -o <file> <dir>/*.profraw`, then `xz -9e <file>`.
