# xl-trap

Catches what would end an [xlang](https://github.com/hasirciogluhq/xlang) program: access violations (segmentation faults), stack
overflows, divisions by zero, illegal instructions and the panics of the language itself. The same on Linux, Windows and macOS, and in
your own kernel.

```sh
xl pkg install github.com/hasirciogluhq/xl-trap
```

```xlang
import * as trap from "github.com/hasirciogluhq/xl-trap"

@entry fn main() -> i32 {
    trap.install()
    ...
}
```

From here on a crash says what happened and where, on stderr, and then ends the program the way it would have ended anyway:

```
fatal: access violation: write to 0x10
  at 0x0000000000402336, thread 30280, code 0xb, detail 0x1
   0  0x0000000000402336  store (crash.xl:7, inlined)
   0  0x0000000000402336  middle (crash.xl:10, inlined)
   0  0x0000000000402336  main (crash.xl:83)

  rax 0x0000000000000001  rbx 0x00007ffc5d0f7e20  rcx 0x000000000042c0c5  rdx 0x0000000000000000
  ...
```

Function names and lines need the table of `xlc --backtrace=on`; without it there are addresses only.

## Turning a crash into a value

```xlang
switch trap.guard(|| { size = readHeader(file) }) {
    case Option.Some(f) { println("bad file: {}", trap.kindName(f.kind)) }
    case Option.None { println("{}", size) }
}
```

Guards nest, and work on every thread. **After a hardware fault the program is not as it was before the guard:**

- The calls in progress are gone without their `defer` statements and destructors. Memory and locks they held stay taken.
- What they were changing is half changed. When the fault came from damaged memory, the damage is still there.
- Go on only when the guarded code shares nothing with the rest that this could break. Otherwise use the guard to say what happened,
  and end the program.

A panic in a guard does run the cleanups, like `try`. Do not switch to another fiber inside a guard.

## API

| | |
|---|---|
| `install()`, `installWith(options)` | Handles the faults of the process. Without it only guards work |
| `uninstall()` | Puts the handlers back that were there before |
| `guard(body) -> Option<Fault>` | Runs `body`; the fault or panic that ended it |
| `enterThread() -> usize`, `leaveThread(token)` | For stack overflows outside a guard on a thread other than the one of `install` |
| `Fault` | `kind`, `access`, `address` (when `hasAddress`), `pc`, `task` (the thread), `code` and `detail` of the platform, `registers`, `frames` |
| `messageOf(&fault)` | The text of a panic |
| `kindName(kind)`, `registerName(i)` | Names for a report |
| `placeOf(address, depth, &place)` | The function, file and line of an address |
| `writeReport(&fault, sink, registers)` | The report above, to any `fn(*u8, usize)`. No allocation, no lock |

| `Options` | |
|---|---|
| `onFault` | Asked about each fault no guard caught. `Action.Report` reports and ends the program, `Exit` ends it without a report, `Resume` goes on with `fault.registers`, which the handler may change |
| `sink` | Where the report goes; stderr by default |
| `registers` | Whether the report has the registers |

`onFault` runs inside the handler of the OS: it must not allocate, take a lock or print with std. A fault or a panic in it is caught,
and the first fault is reported. When several threads fault at once, one is reported and the others wait.

## In a kernel

`xl-trap/kernel` takes the exceptions of the CPU itself. It imports no stdlib and allocates nothing.

```xlang
import * as trap from "github.com/hasirciogluhq/xl-trap/kernel"

fn kernelMain() {
    // after the kernel has set up its stack, page tables and interrupt table
    local options = trap.defaultOptions(serialWrite)      // fn(*u8, usize)
    trap.install(&options)

    local f = trap.guard(|| { probeDevice() })
    if f.kind != trap.Kind.None { ... }
}

register(panic) fn onPanic(message: *u8) -> never {
    trap.panicked(message)
    while true { }
}
```

| `Options` of a kernel | |
|---|---|
| `onFault` | As above, with the interrupts off. A kernel that pages on demand answers its page faults here with `Resume`; `fault.fromUser` says whether a program did it |
| `sink`, `registers` | As above |
| `task` | A number for the running task, never the same for two at a time |
| `halt` | Stops the machine after a report |
| `doubleFaultStack` | x86-64: the IST entry for the double fault, when the kernel has its own task state segment. Otherwise the library loads one |
| `ownVectors` | arm64: false when the kernel has its own vector table, which then branches to `syncEntry` |

A `Fault` is about 1 KiB and lives on the stack of its guard: give kernel stacks 16 KiB or more. A panic in a guard runs no cleanups here. `install` works on the CPU that calls
it; the double-fault stack and the emergency stack of arm64 exist once, so a kernel with several CPUs gives each its own IST stack.

## What can be caught

| | reported | guard goes on | not caught |
|---|---|---|---|
| **Linux** x86-64, arm64 | access violation, stack overflow, bus error, illegal instruction, breakpoint, `abort`, panic; division by zero, floating-point traps on x86-64 | all of these but `abort` | `SIGKILL`, the out-of-memory killer |
| **Windows** x86-64, arm64 | the same but `abort`; also integer overflow | all of these but breakpoints | `TerminateProcess`, `__fastfail`, heap corruption found by Windows |
| **macOS** x86-64, arm64 | as on Linux | as on Linux | `SIGKILL` |
| **your kernel** x86-64 | exceptions 0, 4 to 6, 8, 10 to 14, 16 to 19, panic | all but the double fault and the machine check. A stack overflow is a double fault | a triple fault, the NMI, faults before `install` |
| **your kernel** arm64 | synchronous exceptions at EL1 and from EL0, panic; also a stack overflow | all of these | SError, faults before `install`, a stack overflow that jumps over the unmapped page |
| Windows drivers, Linux kernel modules, Cortex-M | | | not supported |

- arm64 has no trap for an integer division by zero. The check of the compiler makes it a panic.
- A stack overflow in a kernel needs an unmapped page below the stack.
- Another handler that was installed before `install` gets a fault after the report. One installed later comes first and decides
  whether this one sees the fault.
- On Linux and macOS the call chain follows frame pointers, so it can end at a C function that keeps none.
- Only the own process, or the kernel's own code, through the documented interfaces of the OS and the CPU.

**Tested:** Linux x86-64 and arm64 and Windows x86-64 by really crashing processes in CI; both kernels in QEMU. Windows on arm64 and macOS
are type-checked in CI and have never run.

## Layout

| | |
|---|---|
| `src/index.xl` | The API for programs, and its tests |
| `src/core/` | The fault, guards, the call chain, the report, what happens when |
| `src/system/` | Linux and macOS (`signal.xl`), Windows |
| `src/kernel/` | The API for kernels; x86-64, arm64 |
| `examples/demo.xl` | A guard and its result |
| `test/e2e/` | Programs and kernels that crash |

`xl test` runs the inline tests, `test/run.sh <xlc> <stdlib dir>` everything.

## License

[Apache-2.0](LICENSE)
