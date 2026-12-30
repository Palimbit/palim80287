# SPDX-License-Identifier: GPL-3.0-or-later
"""Strict Verilator lint of palim80287: default parameters and the machine profile."""
import argparse
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OWN = ['rtl/palim80287.sv', 'rtl/palim80287_front.sv']
# The palim8087 files below the front end, in vendor/palim8087.
CORE = [
    'rtl/palim8087_numeric_memory_slice.sv',
    'rtl/palim8087_operand_memory_transfer.sv',
    'rtl/palim8087_memory_arbiter.sv',
    'rtl/palim8087_context_memory_transfer.sv',
    'rtl/palim8087_memory_word_port.sv',
    'rtl/palim8087_context_header_check.sv',
    'rtl/palim8087_numeric_slice.sv',
    'rtl/palim8087_fpatan_pc64_general.sv',
    'rtl/palim8087_load_convert.sv',
    'rtl/palim8087_context_slice.sv',
    'rtl/palim8087_context_transfer.sv',
    'rtl/palim8087_environment_codec.sv',
    'rtl/palim8087_context_decode.sv',
    'rtl/palim8087_pointer_state.sv',
    'rtl/palim8087_remainder.sv',
    'rtl/palim8087_scale_round.sv',
    'rtl/palim8087_store_convert.sv',
    'rtl/palim8087_store_decode.sv',
    'rtl/palim8087_sqrt.sv',
    'rtl/palim8087_transfer_decode.sv',
    'rtl/palim8087_compare.sv',
    'rtl/palim8087_compare_decode.sv',
    'rtl/palim8087_memory_decode.sv',
    'rtl/palim8087_extract.sv',
    'rtl/palim8087_arithmetic.sv',
    'rtl/palim8087_round.sv',
    'rtl/palim8087_round_port.sv',
    'rtl/palim8087_arithmetic_decode.sv',
    'rtl/palim8087_arithmetic_special.sv',
    'rtl/palim8087_load_decode.sv',
    'rtl/palim8087_serial_control_slice.sv',
    'rtl/palim8087_control_state.sv',
    'rtl/palim8087_control_decode.sv',
    'rtl/palim8087_serial_register_file.sv',
    'rtl/palim8087_logarithm.sv',
    'rtl/experimental/palim8087_fbstp_fractional.sv',
]
PROFILE = [
    'EXPERIMENTAL_F2XM1',
    'EXPERIMENTAL_FPTAN',
    'EXPERIMENTAL_LOGARITHM',
    'EXPERIMENTAL_FPATAN_TINY',
    'EXPERIMENTAL_FPATAN_PC64_GENERAL',
    'EXPERIMENTAL_FPATAN_PC64_VECTORING',
    'EXPERIMENTAL_FPATAN_NO_ROTATION',
    'EXPERIMENTAL_FPATAN_ZERO_Y',
    'EXPERIMENTAL_FPATAN_SIGNED',
    'EXPERIMENTAL_FPATAN_RAW_SPECIAL',
    'EXPERIMENTAL_FPATAN_SUB33',
    'EXPERIMENTAL_FPATAN_PC64_GAP33',
    'EXPERIMENTAL_FBSTP_FRACTIONAL',
    'EXPERIMENTAL_ROUND_C1',
]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verilator', type=Path, required=True, help='verilator or verilator_bin executable')
    parser.add_argument('--verilator-root', type=Path)
    args = parser.parse_args()
    env = os.environ.copy()
    if args.verilator_root:
        env['VERILATOR_ROOT'] = str(args.verilator_root)
    files = [str(ROOT / f) for f in OWN] + [str(ROOT / 'vendor/palim8087' / f) for f in CORE]
    failed = False
    for name, parameters in [('defaults', []), ('profile', [f"-G{p}=1'b1" for p in PROFILE])]:
        run = subprocess.run([str(args.verilator), '--lint-only', '-Wall', '--top-module', 'palim80287',
                              *parameters, *files], env=env, capture_output=True, text=True, timeout=120)
        print(name, 'PASS' if run.returncode == 0 else 'FAIL')
        if run.returncode:
            print((run.stdout + run.stderr)[-4000:])
            failed = True
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
