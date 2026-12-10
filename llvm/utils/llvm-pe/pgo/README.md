# Profiles for the release builds

The release workflow (`.github/workflows/windows-toolchain-release.yml`) builds clang and lld with PGO from these
indexed profiles (`LLVM_PROFDATA_FILE`), so a release runs one build stage and no training.

| File | Toolchain | Trained on |
|---|---|---|
| `windows-x86_64.profdata` | the Windows job (clang-cl, lld-link, ld.lld, llvm-lib) | MaiCord's Windows client (clang for x86-64, lld-link's full-LTO link), its Linux client cross-built on Windows (clang for x86-64 Linux, ld.lld's LTO link) and its Android image (clang -Oz for arm64, ld.lld) |
| `linux-x86_64.profdata` | the Linux job (clang, ld.lld, llvm-ar) | MaiCord's Linux client built on Linux (`tools/build.sh`: clang and ld.lld's LTO link), and its link once more |

Both come from the source of toolchain-2026.12.09.1 (8473b9617) and MaiCord's build tool at 011cbf1b8, merged with
`llvm-profdata merge --sparse` (functions the training never ran keep no profile, so the compiler treats them as it
would without PGO, not as cold). The instrumented Windows build was compiled by toolchain-2026.12.09.1, the Linux one
by toolchain-2026.11.30.2: each job's bootstrap must be the compiler of its profile's instrumented build. The host
compiler shapes the control flow that PGO sees, and under another host 303 Windows functions lost their profile.

A function whose code changed since the training has a profile that no longer matches: clang drops it with a
`function control flow change detected (hash mismatch)` warning and compiles that function without PGO. Train again
when the release's link time drifts back toward the build without profiles, or when a job's bootstrap moves. To
train:

1. Build the release configuration with the job's bootstrap, `LLVM_BUILD_INSTRUMENTED=IR`, `LLVM_PROFILE_DATA_DIR`
   and without LTO. The bootstrap needs compiler-rt's profile runtime in its resource directory
   (`clang_rt.profile.lib`, `libclang_rt.profile.a`) for the link.
2. Build MaiCord with that toolchain in a directory named `toolchain-<pinned tag>/bin` (the build tool gives the
   fork's options only to a toolchain under that name), clean, for each system above.
3. `llvm-profdata merge --sparse -o <file> <dir>/*.profraw`.
