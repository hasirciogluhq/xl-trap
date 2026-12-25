# xl-trap

Catching faults and panics in programs and in kernels, for the xlang programming language.

## Rules

- Repo content is English. User chat is Turkish.
- Never add `Co-Authored-By` trailers or any AI attribution to commits, pull requests or files.
- Conventional Commits. release-please makes the releases; never edit `CHANGELOG.md` or `.release-please-manifest.json`, or push a
  version tag, by hand.
- Code lives in `src/`. Unit tests are inline `@test` functions next to the code; only what ends a process or needs a machine is a
  program in `test/e2e/`.
- `src/core/` and `src/kernel/` import no stdlib, allocate nothing and make no system call: kernels use them.
- What runs in a handler allocates nothing and takes no lock but the spin locks of `core/guard.xl` and `core/policy.xl`.
- Documented interfaces of the OS and the CPU only; the own process or the kernel's own code only.
- The README says per platform what is caught, what a guard survives and what was tested. Keep it true in the same change.

## Test

`test/run.sh <xlc> <stdlib dir>` is what CI runs. arm64 on an x86-64 host: `qemu-aarch64-static`, which does not say whether an access
was a read or a write. Windows: Wine keeps too little stack to report an overflow outside a guard; trust Windows CI for that.
