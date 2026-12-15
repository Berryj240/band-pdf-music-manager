Stockfish 11 for Band Chess (strengths 5 and 6 on Kobos)

stockfish-arm   Stockfish 11, built for 32-bit ARM Linux (armv7, hard float, statically
                linked, stripped) so it runs on Kobos without needing any libraries.
                Built 24 Oct 2026 from the official source at tag sf_11
                (https://github.com/official-stockfish/Stockfish/tree/sf_11,
                commit c3483fa9a7d7c0ffa9fcc32b467ca844cfb63790) with:
                    make build ARCH=armv7 COMP=gcc COMPCXX=arm-linux-gnueabihf-g++ EXTRALDFLAGS=-static
                and then arm-linux-gnueabihf-strip.

Stockfish is free software under the GNU General Public License version 3
(Stockfish-COPYING.txt). Its source code is at the link above; Band Chess only starts it as a
separate program and talks to it through its standard text interface (UCI).

Band Chess picks engines/stockfish-<cpu> (jit.arch, "arm" on Kobos). It is never used on
Android (Tolinos): Android won't run programs from the plugins folder, so the Lua computer
plays every strength there. If it doesn't start or answer on a Kobo, the Lua computer is
used instead for the rest of that KOReader session.
