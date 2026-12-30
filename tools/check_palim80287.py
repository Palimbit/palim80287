# SPDX-License-Identifier: GPL-3.0-or-later
"""Bus-level simulation of the palim80287 front end with the palim8087 slice.

A script plays the 80286 side (I/O ports, PEREQ/PEACK# operand words). Numeric
results are predicted by the exact oracles in verification/ (load, store,
arithmetic) of the pinned palim8087. The ESC writes to 00F8h/00FCh follow the 80286 sequence captured
without an 80287 (docs/palim80287-stage2-20261218.md); operand transfers,
FNSTSW AX and the 00F8h status read remain project assumptions.
"""
import argparse
import concurrent.futures
import hashlib
import json
import os
import random
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CORE = 'vendor/palim8087'  # numeric unit and its exact oracles, pinned submodule
sys.path.insert(0, str(ROOT / CORE / 'verification'))
from load_reference import convert as load_convert  # noqa: E402
from store_reference import convert_store  # noqa: E402
from arithmetic_reference import evaluate  # noqa: E402

# (load escape, load group, store escape, store group, bytes) per oracle format.
FORMATS = {0: (0xdf, 0, 0xdf, 3, 2), 1: (0xdb, 0, 0xdb, 3, 4), 2: (0xdf, 5, 0xdf, 7, 8),
           3: (0xd9, 0, 0xd9, 3, 4), 4: (0xdd, 0, 0xdd, 3, 8), 5: (0xdb, 5, 0xdb, 7, 10),
           6: (0xdf, 4, 0xdf, 6, 10)}
NAMES = ['m16int', 'm32int', 'm64int', 'm32real', 'm64real', 'm80real', 'm80bcd']


def modrm(group):
    return (group << 3) | 6   # mod 00, r/m 110: direct address


class Script:
    def __init__(self):
        self.lines = []
        self.checks = 0
        self.ip = 0x0100

    def raw(self, text):
        self.lines.append(text)

    def memory(self, address, data):
        for i in range(0, len(data), 2):
            self.raw(f'M {address+i:05x} {int.from_bytes(data[i:i+2], "little"):04x}')

    def check(self, address, data, label):
        self.raw(f'# {label}')
        for i in range(0, len(data), 2):
            self.raw(f'C {address+i:05x} {int.from_bytes(data[i:i+2], "little"):04x}')
            self.checks += 1

    def esc(self, esc, rm, seg=0x0000, off=0x0000, cs=0x1000, ip=None, wait=1):
        if ip is None:
            ip = self.ip
            self.ip += 4
        self.raw(f'E {esc:02x} {rm:02x} {cs:04x} {ip:04x} {seg:04x} {off:04x} {wait}')
        return cs, ip

    def pin(self, name, value):
        self.raw(f'P {name} {value:x}')
        self.checks += 1

    def status(self, value, mask, ax=False):
        self.raw(f'{"A" if ax else "S"} {value:04x} {mask:04x}')
        self.checks += 1


def to_bytes(value, size):
    return (value & ((1 << (8*size)) - 1)).to_bytes(size, 'little')


def operands(rng, fmt):
    """Finite, normal, in-range values that every format round-trips."""
    if fmt < 3:
        width = [16, 32, 64][fmt]
        return [1, (1 << (width-1)) - 1, (-(1 << (width-1))) & ((1 << width)-1)] + \
               [rng.randrange(1 << width) for _ in range(5)]
    if fmt == 3:
        return [0x3f800000, 0xc0490fdb] + [(rng.getrandbits(1) << 31) | (rng.randrange(1, 255) << 23) |
                                           rng.getrandbits(23) for _ in range(6)]
    if fmt == 4:
        return [0x3ff0000000000000, 0x400921fb54442d18] + [(rng.getrandbits(1) << 63) |
            (rng.randrange(1, 2047) << 52) | rng.getrandbits(52) for _ in range(6)]
    if fmt == 5:
        return [0x3fff8000000000000000] + [(rng.getrandbits(1) << 79) | (rng.randrange(1, 32767) << 64) |
                                           (1 << 63) | rng.getrandbits(63) for _ in range(7)]
    digits = lambda: sum(rng.randrange(10) << (4*i) for i in range(18))  # noqa: E731
    return [(rng.getrandbits(1) << 79) | digits() for _ in range(8)]


def build(rng):
    s = Script()
    a_in, a_ext, a_out = 0x12340, 0x12400, 0x12480
    s.raw('# reset state')
    s.esc(0xdb, 0xe3)                        # FNINIT
    s.esc(0xd9, modrm(7), 0x2000, 0x0000)    # FNSTCW
    s.raw('W')
    s.check(0x20000, to_bytes(0x03ff, 2), 'FNINIT control word of the reused 8087 slice')
    s.status(0x0000, 0xffff, ax=True)
    s.status(0x0000, 0x7fff)
    s.raw('# FLDCW / FNSTCW')
    s.memory(0x20010, to_bytes(0x037f, 2))
    s.esc(0xd9, modrm(5), 0x2000, 0x0010)    # FLDCW
    s.esc(0xd9, modrm(7), 0x2000, 0x0020)    # FNSTCW
    s.raw('W')
    s.check(0x20020, to_bytes(0x037f, 2), 'FLDCW then FNSTCW')
    # Loads and stores of every format, rounding to nearest, PC=64.
    for fmt, (lesc, lgroup, sesc, sgroup, size) in FORMATS.items():
        for value in operands(rng, fmt):
            ext, tag, flags, unsupported, _ = load_convert(fmt, value)
            assert not unsupported and not flags
            s.memory(a_in, to_bytes(value, size))
            s.esc(lesc, modrm(lgroup), a_in >> 4, a_in & 15)
            s.esc(0xdb, modrm(7), a_ext >> 4, a_ext & 15)          # FSTP m80
            s.raw('W')
            s.check(a_ext, to_bytes(ext, 10), f'FLD {NAMES[fmt]} {value:x}')
            s.esc(0xdb, modrm(5), a_ext >> 4, a_ext & 15)          # FLD m80
            s.esc(sesc, modrm(sgroup), a_out >> 4, a_out & 15)
            s.raw('W')
            stored, sflags, sunsupported, _ = convert_store(fmt, ext, tag, 0)
            assert not sunsupported and not (sflags & ~32)
            s.check(a_out, to_bytes(stored, size), f'FSTP {NAMES[fmt]}')
    s.status(0x0000, 0x3800)                 # stack balanced, TOP=0
    # Arithmetic: register and memory forms against the exact oracle.
    for _ in range(12):
        x = (rng.getrandbits(1) << 79) | (rng.randrange(16000, 16760) << 64) | (1 << 63) | rng.getrandbits(63)
        y = (rng.getrandbits(1) << 79) | (rng.randrange(16000, 16760) << 64) | (1 << 63) | rng.getrandbits(63)
        m = (rng.getrandbits(1) << 63) | (rng.randrange(900, 1150) << 52) | rng.getrandbits(52)
        my = load_convert(4, m)[0]
        s.memory(0x30000, to_bytes(x, 10))
        s.memory(0x30010, to_bytes(y, 10))
        s.memory(0x30020, to_bytes(m, 8))
        s.esc(0xdb, modrm(5), 0x3000, 0x0010)  # FLD y
        s.esc(0xdb, modrm(5), 0x3000, 0x0000)  # FLD x
        s.esc(0xde, 0xc1)                      # FADDP ST(1),ST
        s.esc(0xdb, modrm(7), 0x3000, 0x0030)  # FSTP m80
        s.esc(0xdb, modrm(5), 0x3000, 0x0000)  # FLD x
        s.esc(0xdc, modrm(1), 0x3000, 0x0020)  # FMUL m64
        s.esc(0xdb, modrm(7), 0x3000, 0x0040)  # FSTP m80
        s.esc(0xdb, modrm(5), 0x3000, 0x0010)  # FLD y
        s.esc(0xdb, modrm(5), 0x3000, 0x0000)  # FLD x
        s.esc(0xd8, 0xf1)                      # FDIV ST,ST(1)
        s.esc(0xdb, modrm(7), 0x3000, 0x0050)  # FSTP m80
        s.esc(0xdd, 0xd8)                      # FSTP ST(0)
        s.raw('W')
        for address, (op, p, q) in [(0x30030, (0, x, y)), (0x30040, (2, x, my)), (0x30050, (3, x, y))]:
            result, rtag, rflags, runsupported, _ = evaluate(op, p, q, 3, 0)
            assert not runsupported and not (rflags & ~32)
            s.check(address, to_bytes(result, 10), f'arithmetic {op}')
    # BUSY# during a long instruction, FNSTSW m16 and FNSTSW AX.
    s.raw('# BUSY')
    s.esc(0xdb, 0xe3)                        # FNINIT: arithmetic above left PE and C1 set
    s.esc(0xd9, modrm(5), 0x2000, 0x0010)    # FLDCW 037Fh
    s.memory(0x30060, to_bytes(0x40018000000000000000, 10))
    s.esc(0xdb, modrm(5), 0x3000, 0x0060)
    s.esc(0xd9, 0xfa, wait=1)                # FSQRT
    s.pin('b', 0)
    s.raw('W')
    s.pin('b', 1)
    s.esc(0xdd, modrm(7), 0x3000, 0x0070)    # FNSTSW m16
    s.raw('W')
    s.check(0x30070, to_bytes(0x3800, 2), 'FNSTSW m16 after exact FSQRT(4) (TOP=7)')
    s.status(0x3800, 0xffff, ax=True)
    s.esc(0xdd, 0xd8)                        # FSTP ST(0)
    s.esc(0xdb, 0xe2)                        # FNCLEX
    s.raw('W')
    # Real-address FNSAVE / FRSTOR with the 8087 pointer image (Figure 8b).
    s.raw('# real-mode FNSAVE/FRSTOR')
    v1 = 0x4000c90fdaa22168c235
    v2 = 0xbffeb17217f7d1cf79ac
    s.memory(0x40000, to_bytes(v1, 10))
    s.memory(0x40010, to_bytes(v2, 10))
    s.esc(0xdb, modrm(5), 0x4000, 0x0000)
    cs, ip = s.esc(0xdb, modrm(5), 0x4000, 0x0010, cs=0xf123, ip=0x4567)
    s.esc(0xdd, modrm(6), 0x5000, 0x0000)    # FNSAVE
    s.raw('W')
    lin_ip = ((cs << 4) + ip) & 0xfffff
    lin_op = ((0x4000 << 4) + 0x0010) & 0xfffff
    header = [0x037f, 0x3000, 0x0fff, lin_ip & 0xffff, ((lin_ip >> 16) << 12) | 0x300 | modrm(5),
              lin_op & 0xffff, (lin_op >> 16) << 12]
    s.check(0x50000, b''.join(to_bytes(w, 2) for w in header), 'FNSAVE real-mode header')
    s.check(0x5000e, to_bytes(v2, 10) + to_bytes(v1, 10), 'FNSAVE ST(0), ST(1)')
    s.esc(0xd9, modrm(7), 0x2000, 0x0030)    # FNSTCW after the save initialization
    s.raw('W')
    s.check(0x20030, to_bytes(0x03ff, 2), 'control word after FNSAVE')
    s.esc(0xdd, modrm(4), 0x5000, 0x0000)    # FRSTOR
    s.esc(0xdb, modrm(7), 0x4000, 0x0020)
    s.esc(0xdb, modrm(7), 0x4000, 0x0030)
    s.raw('W')
    s.check(0x40020, to_bytes(v2, 10), 'FRSTOR then FSTP ST(0)')
    s.check(0x40030, to_bytes(v1, 10), 'FRSTOR then FSTP ST(1)')
    # Unmasked zero divide: ERROR#, then FNCLEX.
    s.raw('# ERROR#')
    s.memory(0x20040, to_bytes(0x037b, 2))
    s.esc(0xd9, modrm(5), 0x2000, 0x0040)    # FLDCW, ZM clear
    s.esc(0xd9, 0xee)                        # FLDZ
    s.esc(0xd9, 0xe8)                        # FLD1
    s.esc(0xd8, 0xf1)                        # FDIV ST,ST(1)
    s.raw('W')
    s.pin('e', 0)
    s.pin('b', 1)
    s.status(0x0084, 0x00bf, ax=True)
    s.status(0x0084, 0x00bf)
    s.esc(0xdb, 0xe2, wait=0)                # FNCLEX
    s.raw('W')
    s.pin('e', 1)
    s.status(0x0000, 0x00bf, ax=True)
    s.esc(0xdb, 0xe3)                        # FNINIT
    s.raw('W')
    # FENI/FDISI are ignored by the front end: no BUSY#, control word unchanged.
    s.raw('# FENI/FDISI')
    s.memory(0x20050, to_bytes(0x037f, 2))
    s.esc(0xd9, modrm(5), 0x2000, 0x0050)
    s.raw('W')
    s.esc(0xdb, 0xe0)
    s.pin('b', 1)
    s.esc(0xdb, 0xe1)
    s.pin('b', 1)
    s.esc(0xd9, modrm(7), 0x2000, 0x0060)
    s.raw('W')
    s.check(0x20060, to_bytes(0x037f, 2), 'FENI/FDISI leave the control word')
    # BUSY# covers every operand word, also with a slow channel: requests occur
    # only while BUSY# is active (210760-002 p. 6-6), and WAIT after a store must
    # find the value written (210920-008 p. 3-127). The testbench checks that
    # PEREQ is never active with BUSY# inactive.
    s.raw('# BUSY# until the last store word')
    s.raw('D 40')
    v3 = 0xc00bd49a7845c2e1f0a3
    s.memory(0x40040, to_bytes(v3, 10))
    s.esc(0xdb, modrm(5), 0x4000, 0x0040)    # FLD m80
    s.esc(0xdb, modrm(7), 0x4000, 0x0050)    # FSTP m80
    s.raw('W')
    s.check(0x40050, to_bytes(v3, 10), 'FSTP m80 with a 40-cycle channel latency')
    s.raw('D 0')
    # Exception 9: the 80286 stops the channel; only FNINIT may follow and it
    # must reset the coprocessor without deadlock (210498-005 p. 9-11;
    # 210920-008 Table 3, p. 3-128).
    s.raw('# FNINIT after a stopped data channel (exception 9)')
    s.raw('L 2')
    s.esc(0xdb, modrm(5), 0x4000, 0x0040)    # FLD m80: two of five words move
    s.raw('T 400')
    s.pin('b', 0)
    s.pin('r', 1)
    s.esc(0xdb, 0xe3, wait=0)                # FNINIT while BUSY# and PEREQ are active
    s.raw('K')
    s.raw('W')
    s.pin('b', 1)
    s.pin('r', 0)
    s.status(0x0000, 0xb8bf, ax=True)        # the IBM AT POST mask after FNINIT
    s.esc(0xdb, modrm(5), 0x4000, 0x0040)    # FLD m80, then a store that stops
    s.raw('L 2')
    s.esc(0xdb, modrm(7), 0x4000, 0x0080)    # FSTP m80: the third word stays buffered
    s.raw('T 400')
    s.pin('b', 0)
    s.pin('r', 1)
    s.esc(0xdb, 0xe3, wait=0)
    s.raw('K')
    s.raw('W')
    s.pin('b', 1)
    s.pin('r', 0)
    s.esc(0xdb, modrm(5), 0x4000, 0x0040)
    s.esc(0xdb, modrm(7), 0x4000, 0x0070)
    s.raw('W')
    s.check(0x40070, to_bytes(v3, 10), 'FLD/FSTP m80 after the FNINIT recovery')
    s.esc(0xd9, modrm(5), 0x2000, 0x0050)    # FLDCW 037Fh again for the images below
    # FSETPM and protected-mode pointer images (Figure 8a).
    s.raw('# FSETPM')
    s.pin('m', 0)
    s.esc(0xdb, 0xe4)
    s.pin('b', 1)
    s.pin('m', 1)
    s.memory(0x61230, to_bytes(0x3ff0000000000000, 8))
    s.esc(0xdd, modrm(0), 0x6123, 0x0000, cs=0x0123, ip=0x4567)        # FLD m64
    s.esc(0xd9, modrm(7), 0x2000, 0x0070, cs=0x0999, ip=0x0999)        # FNSTCW: no pointer update
    s.esc(0xd9, modrm(6), 0x7000, 0x0000, cs=0x0888, ip=0x0888)        # FNSTENV
    s.raw('W')
    s.check(0x70000, b''.join(to_bytes(w, 2) for w in [0x037f, 0x3800, 0x3fff, 0x4567, 0x0123, 0x0000, 0x6123]),
            'FNSTENV protected-mode image after FLD m64')
    s.esc(0xd9, 0xe8, cs=0x0abc, ip=0x0def)                               # FLD1 register form
    s.esc(0xd9, modrm(6), 0x7000, 0x0010, cs=0x0888, ip=0x0888)
    s.raw('W')
    s.check(0x70016, b''.join(to_bytes(w, 2) for w in [0x0def, 0x0abc, 0x0000, 0x6123]),
            'register form updates only the instruction pointer')
    env = [0x037f, 0x3000, 0x0fff, 0x1111, 0x2222, 0x3333, 0x4444]
    s.memory(0x70100, b''.join(to_bytes(w, 2) for w in env))
    s.esc(0xd9, modrm(4), 0x7010, 0x0000)                                # FLDENV
    s.esc(0xd9, modrm(6), 0x7000, 0x0020)
    s.raw('W')
    s.check(0x70020, b''.join(to_bytes(w, 2) for w in env), 'FLDENV/FNSTENV protected-mode round trip')
    s.esc(0xdd, modrm(6), 0x7100, 0x0000, cs=0x0777, ip=0x0777)          # FNSAVE
    s.raw('W')
    s.check(0x71000, b''.join(to_bytes(w, 2) for w in env), 'FNSAVE protected-mode header')
    s.esc(0xdd, modrm(4), 0x7100, 0x0000)                                # FRSTOR
    s.esc(0xd9, modrm(6), 0x7000, 0x0030)
    s.raw('W')
    s.check(0x70030, b''.join(to_bytes(w, 2) for w in env), 'FRSTOR protected-mode pointers')
    s.esc(0xdb, 0xe3)                                                    # FNINIT keeps protected mode
    s.raw('W')
    s.pin('m', 1)
    s.raw('R')
    s.pin('m', 0)
    return s


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--iverilog-bin', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--jobs', type=int, default=4, help='simulations run at the same time')
    args = parser.parse_args()
    out = args.output.resolve()
    if not out.is_relative_to(ROOT / 'build') or out.exists():
        parser.error('a new directory inside build/ is required')
    out.mkdir(parents=True)
    suffix = '.exe' if os.name == 'nt' else ''
    compiler = args.iverilog_bin.resolve() / ('iverilog' + suffix)
    runtime = args.iverilog_bin.resolve() / ('vvp' + suffix)
    script = build(random.Random(0x80287))
    script_file = out / 'script.txt'
    script_file.write_text('\n'.join(script.lines) + '\n', encoding='ascii', newline='\n')
    sources = [p.relative_to(ROOT).as_posix() for d in ['rtl', CORE + '/rtl', CORE + '/rtl/experimental']
               for p in sorted((ROOT / d).glob('*.sv'))]
    snapshot = out / 'source'
    for s in sources + ['sim/palim80287_tb.sv']:
        target = snapshot / s
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes((ROOT / s).read_bytes())
    mutations = {
        'pereq-held-through-peack': ('rtl/palim80287_front.sv', '!(peack_seen || (peack_fall && pereq))', '1\'b1'),
        'no-protected-substitution': ('rtl/palim80287_front.sv', 'wire substitute=protected_mode &&', 'wire substitute=1\'b0 &&'),
        'linear-without-segment': ('rtl/palim80287_front.sv', 'linear={selector,4\'d0}+{4\'d0,offset};', 'linear={4\'d0,offset};'),
        'busy-includes-pending': ('rtl/palim80287_front.sv', '(slice_busy && !slice_interrupt_pending)', 'slice_busy'),
        'no-busy-tail': ('rtl/palim80287_front.sv', "8'(BUSY_TAIL)", "8'd0"),
        'busy-ends-before-last-store-word': ('rtl/palim80287_front.sv', 'in_flight || write_buffer_full ||',
                                             'in_flight ||'),
        'opcode-and-modrm-swapped': ('rtl/palim80287_front.sv', 'arriving_modrm=command_word[15:8];',
                                     'arriving_modrm=command_word[7:0];'),
        'fninit-keeps-word-buffers': ('rtl/palim80287_front.sv',
                                      'read_buffer_valid<=0;write_buffer_full<=0;write_low_valid<=0;peack_seen<=0;\n'
                                      '            end',
                                      'end'),
    }
    env = os.environ.copy()
    env['PATH'] = str(compiler.parent) + os.pathsep + env.get('PATH', '')

    def simulate(case):
        name, change = case
        rtl = [snapshot / s for s in sources]
        if change:
            path, old, new = change
            text = (snapshot / path).read_text(encoding='utf-8')
            assert text.count(old) == 1, (name, text.count(old))
            mutated = out / (name + '.sv')
            mutated.write_bytes(text.replace(old, new).encode('utf-8'))
            rtl = [mutated if p == snapshot / path else p for p in rtl]
        image = out / (name + '.vvp')
        compile_run = subprocess.run([str(compiler), '-g2012', '-s', 'palim80287_tb', '-o', str(image),
                                      *[str(p) for p in rtl], str(snapshot / 'sim/palim80287_tb.sv')],
                                     capture_output=True, env=env, timeout=300)
        (out / (name + '-compile.log')).write_bytes(compile_run.stdout + compile_run.stderr)
        assert compile_run.returncode == 0, compile_run.stderr.decode(errors='replace')[-3000:]
        run = subprocess.run([str(runtime), str(image), '+script=' + str(script_file)],
                             capture_output=True, env=env, timeout=3600)
        log = run.stdout + run.stderr
        (out / (name + '.log')).write_bytes(log)
        match = re.search(rb'PASS palim80287: (\d+) checks, (\d+) operand words, (\d+) busy cycles', run.stdout)
        if name == 'baseline':
            assert run.returncode == 0 and match, log.decode(errors='replace')[-3000:]
        else:
            assert not match and b'FATAL' in log, 'undetected mutant ' + name
        return match, dict(name=name, exit_code=run.returncode, rejected=name != 'baseline',
                           log_sha256=hashlib.sha256(log).hexdigest())

    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        results = list(pool.map(simulate, [('baseline', None)] + list(mutations.items())))
    passed_line = results[0][0]
    steps = [step for _, step in results]
    checks, words, busy = (int(passed_line[i]) for i in (1, 2, 3))
    assert checks == script.checks, (checks, script.checks)
    result = dict(
        schema='palim80287-front-v2', passed=True, checks=checks, operand_words=words, busy_cycles=busy,
        mutants_rejected=len(mutations), steps=steps,
        script_sha256=hashlib.sha256(script_file.read_bytes()).hexdigest(),
        source_git_lf_sha256={s: hashlib.sha256((ROOT / s).read_bytes().replace(b'\r\n', b'\n')).hexdigest()
                              for s in sources + ['sim/palim80287_tb.sv', 'tools/check_palim80287.py']},
        tools_sha256={t.name: hashlib.sha256(t.read_bytes()).hexdigest() for t in [compiler, runtime]},
        native_bus_qualified=False, original_instruction_timing=False, physical_80287_compared=False,
        qualification='Simulation only. Bus-level 80286 stand-in: ESC writes in the 80286 order captured '
                      'without an 80287 (SingleStepTests via palim286), operand transfers and FNSTSW AX by '
                      'project assumption; '
                      'numeric results against exact load/store/arithmetic oracles; protected-mode images '
                      'against Intel 210920-008 Figure 8a. No captured operand transfer with an 80287, no timing.')
    (out / 'result.json').write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8', newline='\n')
    print(json.dumps(dict(passed=True, checks=checks, operand_words=words, mutants_rejected=len(mutations),
                          output=str(out))))


if __name__ == '__main__':
    main()
