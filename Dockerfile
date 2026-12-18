# syntax=docker/dockerfile:1
FROM ubuntu:24.04
LABEL maintainer="gl0bal01 <gl0bal01@users.noreply.github.com>"

ENV DEBIAN_FRONTEND=noninteractive \
    TZ=UTC \
    PIPX_HOME=/opt/pipx \
    PIPX_BIN_DIR=/usr/local/bin \
    PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin

SHELL ["/bin/bash", "-eo", "pipefail", "-c"]

# Layer 1: System packages
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    apt-get update && apt-get install -y --no-install-recommends \
        build-essential gcc-multilib g++-multilib liblzma-dev elfutils \
        wabt \
        libc6-i386 libc6-dev-i386 \
        gdb-multiarch patchelf strace ltrace \
        xxd binutils file less hexedit \
        curl wget socat netcat-openbsd nmap tcpdump tshark lsof gnupg \
        git unzip p7zip-full jq tmux zsh vim neovim sudo procps bsdmainutils libfuse2 zstd upx \
        x11-apps libx11-dev libgl1 libegl1 libegl-mesa0 libglx-mesa0 libosmesa6 libopengl0 \
        libxcb-icccm4 libxcb-image0 libxcb-keysyms1 libxcb-render-util0 \
        libxcb-render0 libxcb-shape0 libxcb-xinerama0 libxcb-xkb1 \
        libxkbcommon-x11-0 libxkbcommon0 \
        openjdk-21-jdk \
        qemu-user qemu-user-static \
        libc6-armhf-cross libc6-arm64-cross \
        llvm clang lld \
        python3 python3-dev python3-pip python3-venv pipx \
        ruby-dev

# Layer 2: Python pwn tools (pipx) — merged into fewer layers
RUN --mount=type=cache,target=/root/.cache/pip \
    pipx install pwntools \
    && pipx install ropper \
    && pipx install ropgadget \
    && pipx install angr \
    && pipx install qiling

# Layer 3: Python libraries (injected into pwntools venv)
RUN --mount=type=cache,target=/root/.cache/pip \
    pipx inject pwntools capstone keystone-engine unicorn z3-solver yara-python r2pipe

# Layer 4: Python CLI tools (pipx)
RUN --mount=type=cache,target=/root/.cache/pip \
    REFINERY_PREFIX='r.' pipx install 'binary-refinery' \
    && pipx install frida-tools \
    && pipx install unblob

# Layer 5: Python tools (pipx/manual)
RUN --mount=type=cache,target=/root/.cache/pip \
    pipx install binwalk

RUN git clone --depth=1 https://github.com/blackploit/hash-identifier /opt/hash-identifier \
    && ln -s /opt/hash-identifier/hash-id.py /usr/local/bin/hash-identifier \
    && chmod +x /opt/hash-identifier/hash-id.py

# Helper script shared by GitHub release downloads (see config/fetch-gh-release.sh)
COPY config/fetch-gh-release.sh /usr/local/bin/fetch-gh-release.sh
RUN chmod +x /usr/local/bin/fetch-gh-release.sh

# opengrep v2.1.0 (released 2026-11-25) renamed its Linux asset manylinux_x86 -> linux_x86. The
# name stays an exact match so the `.cert` and `.sig` siblings are never taken by mistake.
RUN --mount=type=secret,id=github_token \
    fetch-gh-release.sh opengrep/opengrep \
        '.assets[] | select(.name == "opengrep_linux_x86") | .browser_download_url' \
        /usr/local/bin/opengrep; \
    chmod +x /usr/local/bin/opengrep; \
    /usr/local/bin/opengrep --version >/dev/null || { echo "ERROR: opengrep binary invalid"; exit 1; }

# Layer 6: Ruby tools
RUN gem install one_gadget seccomp-tools

# Layer 7: GDB plugins
RUN git clone --depth=1 https://github.com/pwndbg/pwndbg /opt/pwndbg \
    && cd /opt/pwndbg && ./setup.sh

RUN git clone --depth=1 https://github.com/hugsy/gef /opt/gef \
    && git clone --depth=1 https://github.com/longld/peda /opt/peda

# GDB shared init (defines init-pwndbg, init-gef, init-peda commands)
COPY config/gdbinit /etc/gdb/gdbinit.d/init-plugins

# GDB switcher and wrapper scripts
COPY config/gdb-pwndbg config/gdb-gef config/gdb-peda config/gdb-switch /usr/local/bin/
RUN chmod +x /usr/local/bin/gdb-pwndbg /usr/local/bin/gdb-gef /usr/local/bin/gdb-peda /usr/local/bin/gdb-switch

# Layer 8: Disassemblers & Decompilers

# radare2 (apt — pre-built)
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    apt-get update && apt-get install -y --no-install-recommends radare2

# rizin (OBS repo — pre-built)
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    echo 'deb http://download.opensuse.org/repositories/home:/RizinOrg/xUbuntu_24.04/ /' > /etc/apt/sources.list.d/rizin.list \
    && curl -fsSL https://download.opensuse.org/repositories/home:RizinOrg/xUbuntu_24.04/Release.key \
       | gpg --dearmor -o /etc/apt/trusted.gpg.d/rizin.gpg \
    && apt-get update && apt-get install -y --no-install-recommends rizin

# Cutter (rizin GUI) — extracted AppImage for Docker compatibility
RUN --mount=type=secret,id=github_token \
    fetch-gh-release.sh rizinorg/cutter \
        '.assets[] | select(.name | test("Linux-x86_64\\.AppImage$")) | .browser_download_url' \
        /tmp/cutter.AppImage; \
    file /tmp/cutter.AppImage | grep -q ELF || { echo "ERROR: Cutter not an ELF"; exit 1; }; \
    chmod +x /tmp/cutter.AppImage; \
    cd /tmp && ./cutter.AppImage --appimage-extract; \
    mv squashfs-root /opt/cutter; \
    ln -s /opt/cutter/AppRun /usr/local/bin/cutter; \
    rm /tmp/cutter.AppImage

# Ghidra (platform-independent zip)
RUN --mount=type=secret,id=github_token \
    fetch-gh-release.sh NationalSecurityAgency/ghidra \
        '.assets[] | select(.name | endswith(".zip")) | select(.name | test("PUBLIC")) | .browser_download_url' \
        /tmp/ghidra.zip; \
    unzip -tq /tmp/ghidra.zip || { echo "ERROR: Ghidra zip corrupt"; exit 1; }; \
    unzip -q /tmp/ghidra.zip -d /opt; \
    ghidra_dir=$(find /opt -maxdepth 1 -mindepth 1 -type d -name 'ghidra_*' -print -quit); \
    [ -n "$ghidra_dir" ] || { echo "ERROR: Ghidra extracted dir not found"; exit 1; }; \
    mv "$ghidra_dir" /opt/ghidra; \
    [ -x /opt/ghidra/ghidraRun ] || { echo "ERROR: ghidraRun missing or not executable"; exit 1; }; \
    ln -s /opt/ghidra/ghidraRun /usr/local/bin/ghidra; \
    rm /tmp/ghidra.zip

# retdec — ships bare binaries in bin/; extract and symlink each into PATH
RUN --mount=type=secret,id=github_token \
    mkdir -p /opt/retdec; \
    fetch-gh-release.sh avast/retdec \
        '.assets[] | select(.name | test("[Ll]inux.*tar")) | .browser_download_url' \
        /tmp/retdec.tar.xz; \
    tar tf /tmp/retdec.tar.xz >/dev/null || { echo "ERROR: retdec archive corrupt"; exit 1; }; \
    tar xf /tmp/retdec.tar.xz -C /opt/retdec; \
    [ -d /opt/retdec/bin ] || { echo "ERROR: retdec bin/ dir missing"; exit 1; }; \
    found=0; for f in /opt/retdec/bin/*; do \
        [ -f "$f" ] && [ -x "$f" ] || continue; \
        ln -s "$f" "/usr/local/bin/$(basename "$f")"; \
        found=1; \
    done; \
    [ "$found" = "1" ] || { echo "ERROR: no executable retdec binaries to symlink"; exit 1; }; \
    rm /tmp/retdec.tar.xz

# IDA Free (Wayback archive — original URL removed by Hex-Rays)
# Installer ships as a bare ELF executable. Validate ELF + size so we fail
# loudly if Wayback returns an HTML error page instead of the binary.
RUN wget -qO /tmp/idafree_linux.run "https://web.archive.org/web/20240921184600if_/https://out7.hex-rays.com/files/idafree84_linux.run"; \
    [ -s /tmp/idafree_linux.run ] || { echo "ERROR: IDA Free download empty (Wayback may be unavailable)"; exit 1; }; \
    file /tmp/idafree_linux.run | grep -q 'ELF .* executable' || { echo "ERROR: IDA Free installer is not an ELF (Wayback returned HTML?)"; exit 1; }; \
    [ "$(stat -c%s /tmp/idafree_linux.run)" -gt 10000000 ] || { echo "ERROR: IDA Free installer too small"; exit 1; }; \
    chmod +x /tmp/idafree_linux.run; \
    /tmp/idafree_linux.run --mode unattended --prefix /opt/idafree; \
    [ -x /opt/idafree/ida64 ] || { echo "ERROR: IDA Free ida64 missing after install"; exit 1; }; \
    ln -s /opt/idafree/ida64 /usr/local/bin/ida64; \
    rm /tmp/idafree_linux.run

# Binary Ninja Free
RUN wget -qO /tmp/binaryninja_free.zip "https://cdn.binary.ninja/installers/binaryninja_free_linux.zip"; \
    [ -s /tmp/binaryninja_free.zip ] || { echo "ERROR: Binary Ninja download empty"; exit 1; }; \
    unzip -tq /tmp/binaryninja_free.zip || { echo "ERROR: Binary Ninja zip corrupt"; exit 1; }; \
    unzip -q /tmp/binaryninja_free.zip -d /opt; \
    [ -x /opt/binaryninja/binaryninja ] || { echo "ERROR: Binary Ninja binary missing at /opt/binaryninja/binaryninja (archive layout changed?)"; exit 1; }; \
    ln -s /opt/binaryninja/binaryninja /usr/local/bin/binaryninja; \
    rm /tmp/binaryninja_free.zip

# ImHex (hex editor for RE)
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    --mount=type=secret,id=github_token \
    fetch-gh-release.sh WerWolv/ImHex \
        '.assets[] | select(.name | test("Ubuntu.*24\\.04.*\\.deb$")) | .browser_download_url' \
        /tmp/imhex.deb; \
    dpkg-deb -I /tmp/imhex.deb >/dev/null || { echo "ERROR: ImHex deb corrupt"; exit 1; }; \
    apt-get update && apt-get install -y --no-install-recommends /tmp/imhex.deb; \
    rm /tmp/imhex.deb

# pycdc (pre-built from decompyle-builds)
RUN --mount=type=secret,id=github_token \
    tok=$(cat /run/secrets/github_token 2>/dev/null || true); \
    curl_auth=(); [ -z "$tok" ] || curl_auth=(-H "Authorization: token ${tok}"); \
    meta=$(curl -fsSL "${curl_auth[@]}" https://api.github.com/repos/extremecoders-re/decompyle-builds/releases/latest); \
    url_pycdc=$(echo "$meta" | jq -er '.assets[] | select(.name == "pycdc.x86_64") | .browser_download_url' | head -1); \
    url_pycdas=$(echo "$meta" | jq -er '.assets[] | select(.name == "pycdas.x86_64") | .browser_download_url' | head -1); \
    [ -n "$url_pycdc" ] && [ -n "$url_pycdas" ] || { echo "ERROR: pycdc/pycdas asset URLs not found"; exit 1; }; \
    wget -qO /usr/local/bin/pycdc "$url_pycdc"; \
    wget -qO /usr/local/bin/pycdas "$url_pycdas"; \
    [ -s /usr/local/bin/pycdc ] && [ -s /usr/local/bin/pycdas ] || { echo "ERROR: pycdc/pycdas download empty"; exit 1; }; \
    file /usr/local/bin/pycdc | grep -q ELF || { echo "ERROR: pycdc not an ELF"; exit 1; }; \
    chmod +x /usr/local/bin/pycdc /usr/local/bin/pycdas

# jd-gui (Java decompiler — pinned URL, validates Java archive)
COPY config/jd-gui /usr/local/bin/jd-gui
RUN mkdir -p /opt/jd-gui; \
    wget -qO /opt/jd-gui/jd-gui.jar \
       "https://github.com/java-decompiler/jd-gui/releases/download/v1.6.6/jd-gui-1.6.6.jar"; \
    [ -s /opt/jd-gui/jd-gui.jar ] || { echo "ERROR: jd-gui download empty"; exit 1; }; \
    unzip -tq /opt/jd-gui/jd-gui.jar >/dev/null || { echo "ERROR: jd-gui jar corrupt"; exit 1; }; \
    chmod +x /usr/local/bin/jd-gui

# Layer 9: Fuzzing & Dynamic Analysis

# AFL++ (apt — pre-built)
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    apt-get update && apt-get install -y --no-install-recommends afl++

# villoc (heap visualization)
RUN git clone --depth=1 https://github.com/wapiflapi/villoc /opt/villoc \
    && ln -s /opt/villoc/villoc.py /usr/local/bin/villoc \
    && chmod +x /opt/villoc/villoc.py

# Layer 10: Pwn Workflow Tools

# libc-database (scripts only — run "cd /opt/libc-database && ./get ubuntu" at runtime to download libcs)
RUN git clone --depth=1 https://github.com/niklasb/libc-database /opt/libc-database \
    && ln -s /opt/libc-database/find /usr/local/bin/libc-find \
    && ln -s /opt/libc-database/identify /usr/local/bin/libc-identify \
    && ln -s /opt/libc-database/dump /usr/local/bin/libc-dump

# pwninit
RUN --mount=type=secret,id=github_token \
    fetch-gh-release.sh io12/pwninit \
        '.assets[] | select(.name == "pwninit") | .browser_download_url' \
        /usr/local/bin/pwninit; \
    file /usr/local/bin/pwninit | grep -q ELF || { echo "ERROR: pwninit not an ELF"; exit 1; }; \
    chmod +x /usr/local/bin/pwninit

# flatter (fast lattice reduction — faster than fpylll's LLL/BKZ on large bases)
#
# Built here rather than mid-event: during PwnSec 26 an agent cloned flatter and
# ran cmake, the build never completed, and no binary was ever produced. Crypto
# agents were then briefed that flatter was available when it was not. The cost is
# paid once, off the clock, instead of failing when minutes matter.
#
# Build verified in a clean ubuntu:24.04 on 2026-09-17. libopenblas-dev is NOT
# optional: without BLAS/LAPACK cmake fails at src/CMakeLists.txt:10, which is the
# kind of missing dep that kills a mid-event build. Input is fplll matrix syntax
# ([[1 0]\n[0 1]]), not comma-separated.
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    apt-get update && apt-get install -y --no-install-recommends \
        cmake libgmp-dev libmpfr-dev libeigen3-dev libfplll-dev libopenblas-dev \
    && git clone --depth=1 https://github.com/keeganryan/flatter /tmp/flatter \
    && cmake -S /tmp/flatter -B /tmp/flatter/build -DCMAKE_BUILD_TYPE=Release \
    && cmake --build /tmp/flatter/build -j"$(nproc)" \
    && cmake --install /tmp/flatter/build \
    && ldconfig \
    && rm -rf /tmp/flatter \
    && command -v flatter \
    && flatter -h >/dev/null 2>&1

# Layer 10b: DFIR / blue team
#
# Added for HTB Holmes-class events: the 2025 edition ran five challenges, three of
# them Windows-artifact or memory forensics, and this image had none of it. Package
# names verified in a clean ubuntu:24.04 on 2026-09-17 — `bulk-extractor` is NOT in
# the 24.04 repos and one bad name aborts the whole apt stage, so it is deliberately
# absent; foremost and the existing binwalk cover carving.
#
# The libyal utils (evtxexport, regfexport, esedbexport) parse EVTX, registry hives
# and ESE databases (SRUM, NTDS) natively, which is why no dotnet runtime and no
# Zimmerman tools are pulled in. Add them only if a challenge needs their specific
# output format.
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    apt-get update && apt-get install -y --no-install-recommends \
        libimage-exiftool-perl sleuthkit libparse-win32registry-perl \
        john john-data hashcat foremost \
        libesedb-utils libevtx-utils libregf-utils libscca-utils libbde-utils pff-tools

# DFIR python tooling (pipx, same layout as Layer 2 so the ctf user gets them)
RUN pipx install volatility3 \
    && pipx install flare-capa \
    && pipx install oletools \
    && pipx install impacket \
    && command -v vol >/dev/null \
    && command -v capa >/dev/null

# chainsaw (EVTX hunting with Sigma rules) — the most-cited tool in the 2025 writeups
RUN --mount=type=secret,id=github_token \
    fetch-gh-release.sh WithSecureOpenSource/chainsaw \
        '.assets[] | select(.name | endswith("x86_64-unknown-linux-gnu.tar.gz")) | .browser_download_url' \
        /tmp/chainsaw.tar.gz \
    && tar xzf /tmp/chainsaw.tar.gz -C /opt \
    && ln -sf "$(find /opt -name chainsaw -type f -executable | head -1)" /usr/local/bin/chainsaw \
    && rm -f /tmp/chainsaw.tar.gz \
    && chainsaw --version

# RegRipper (registry plugins; perl, not packaged)
RUN git clone --depth=1 https://github.com/keydet89/RegRipper4.0 /opt/regripper \
    && printf '#!/bin/sh\nexec perl /opt/regripper/rip.pl "$@"\n' > /usr/local/bin/rip \
    && chmod +x /usr/local/bin/rip

# vol-analyze (gl0bal01/volatility-toolkit) — drives volatility3 across a whole dump
RUN git clone --depth=1 https://github.com/gl0bal01/volatility-toolkit /opt/volatility-toolkit \
    && ln -sf /opt/volatility-toolkit/scripts/vol-analyze.sh /usr/local/bin/vol-analyze \
    && chmod +x /opt/volatility-toolkit/scripts/vol-analyze.sh

# Layer 10c: REA (Ghidra driven from a CLI)
#
# `rea` (npm rea-agents) imports a binary into headless Ghidra and exposes search,
# xrefs, decompile and read-bytes as shell commands. Used as a CLI only, never as an
# MCP server. Node comes from the official tarball (not apt: 24.04 ships Node 18);
# both versions are pinned. Verified 2026-10-18 against Ghidra 12.1.2 + JDK 21.
ARG NODE_VERSION=22.23.2
# SHA-256 from https://nodejs.org/dist/v22.23.2/SHASUMS256.txt (node-v22.23.2-linux-x64.tar.xz)
ARG NODE_SHA256=d60acfe00a2932254bb0ad20e01b0d74397a0875595de719654b214f4b03f307
# --ignore-scripts: no lifecycle script of rea-agents or its (unpinned) transitive deps runs as
# root. rea needs none of them; the build proves it (command -v rea, and doctor --rea smoke).
RUN curl -fsSL -o /tmp/node.tar.xz "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz" \
    && echo "${NODE_SHA256}  /tmp/node.tar.xz" | sha256sum -c - \
    && tar -xJf /tmp/node.tar.xz -C /usr/local --strip-components=1 \
    && rm /tmp/node.tar.xz \
    && npm install --global --ignore-scripts rea-agents@6.7.0 \
    && npm cache clean --force \
    && command -v rea >/dev/null
ENV GHIDRA_INSTALL_DIR=/opt/ghidra

# Layer 11: User Setup & Shell
ARG CTF_UID=1000
ARG CTF_GID=1000
RUN { userdel -r ubuntu 2>/dev/null || true; } \
    && { groupdel ubuntu 2>/dev/null || true; } \
    && groupadd -f -g ${CTF_GID} ctf \
    && useradd -m -s /bin/zsh -u ${CTF_UID} -g ${CTF_GID} -G sudo ctf \
    && echo "ctf ALL=(ALL) NOPASSWD:ALL" >> /etc/sudoers \
    && mkdir -p /ctf && chown ctf:ctf /ctf

# MOTD with post-build notes
RUN printf '%s\n' \
        '' \
        '=== pwndocker-reverse ===' \
        'Note: install decomp2dbg yourself ("pipx install decomp2dbg && decomp2dbg --install") for Ghidra/Cutter GDB integration.' \
        'Use "gdb-switch {pwndbg|gef|peda}" to change default GDB plugin.' \
        '' > /etc/motd

# Layer 12: GUI launchers
COPY config/start-cutter.sh config/start-ghidra.sh /usr/local/bin/
RUN chmod +x /usr/local/bin/start-cutter.sh /usr/local/bin/start-ghidra.sh

# pwndbg's gdbinit.py runs `uv pip install --reinstall` on every launch
# when the install dir is read-only for the calling user, which prints a
# scary "Permission denied" error. /opt/pwndbg is owned by root (built in
# layer 7), so the ctf user always hits this. Disable the auto-update.
ENV PWNDBG_NO_AUTOUPDATE=1

USER ctf

# oh-my-zsh
RUN sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended

# Pre-populated history (copied AFTER oh-my-zsh install so the installer
# cannot overwrite it). --chown avoids a separate root chown step.
COPY --chown=ctf:ctf config/zsh_history /home/ctf/.zsh_history

# Set default GDB plugin to pwndbg
RUN gdb-switch pwndbg

WORKDIR /ctf
CMD ["zsh"]
