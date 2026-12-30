# palim80287

**License: GPL-3.0-or-later** (see [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md)).
Copyright (c) 2026 rtzor (Palimbit).

palim80287 is an FPGA implementation of the 80287 numeric processor extension,
written in SystemVerilog for 80286 machine cores. It attaches to the CPU
through the pins of the chip: NPS1#/NPS2, CMD0/CMD1, NPRD#/NPWR#,
PEREQ/PEACK#, BUSY# and ERROR#. It is used by the Olivetti PCS 286 core.

This project is not affiliated with, endorsed by or sponsored by Intel
Corporation. "Intel" and "80287" are used only to name the chip this core
models.

## Version

0.1.0

The tag `v0.1.0` of this repository marks the commit of this version. Its RTL is
the one of commit `b9cccc4` of `palim80287-dev`, the development repository.

It carries one other component inside, as a submodule:

| Component | Version | Folder |
| --- | --- | --- |
| [palim8087](https://github.com/Palimbit/palim8087) | 0.1.0 | `vendor/palim8087` |

## Structure

| Part | Where |
| --- | --- |
| Processor-extension bus interface, real and protected mode pointers | `rtl/palim80287_front.sv` |
| Top level | `rtl/palim80287.sv` |
| Numeric unit (registers, conversions, arithmetic, transcendentals) | `vendor/palim8087`, pinned submodule |

The numeric unit is shared with palim8087. Intel's *80286 and 80287
Programmer's Reference Manual* (210498-005) describes the 80287 as "highly
compatible with its predecessor" (p. 1-1), says that most 8087 object programs
run on it without change (p. 2-1), and lists the differences between the two
chips in Appendix B of its 80287 part (pp. B-1, B-2): error signalling,
FENI/FDISI, saved pointers, exceptions 7, 9 and 13, and synchronization. None
is a numeric difference. The manual does not say that both chips have the same
internal unit, and no physical 80287 has been compared yet; if a measurement
shows a difference, it belongs in this repository.

A fix to the numeric unit is made in palim8087 and arrives here by moving the
submodule.

## Status

Experimental, without any warranty (GPL-3.0). It is not a complete 80287:

- The open interface questions are listed in
  [docs/palim80287-stage2-20261218.md](docs/palim80287-stage2-20261218.md).
- Timing per instruction is not that of the original chip.
- Numeric results have not been compared with a physical 80287.

The two documents of `docs/` were written while this component was a branch of
palim8087; "this repository" and paths such as `tools/check_extended.py` refer
to it there.

## Using it in a core

Compile the two files of `rtl/` and the palim8087 files listed in
`tools/check_lint.py` (`CORE`); `PROFILE` in the same file is the parameter
profile used by the machine cores. A core that also has its own copy of
palim8087 must use the commit pinned here.

## Checks

```
git submodule update --init
python tools/check_palim80287.py --iverilog-bin <dir> --output build/front
python tools/check_lint.py --verilator <executable>
```

The first runs a bus-level 80286 stand-in against exact load, store and
arithmetic oracles, and confirms that eight faulty variants are rejected. It
does not cover transcendental results; those checks are in palim8087.

## How it was made

This component was made with generative AI through agentic development: AI
coding agents did the work under the author's direction.
