# Minimal compile-offload image for vutuv.
#
# Deliberately NOT the Nix flake. This exists only to run `mix compile`
# somewhere with more RAM than the 2 GiB dev box (the full compile OOMs
# there). It mirrors CI's toolchain (see .github/workflows/ci.yml): Elixir
# 1.20.0 / OTP 28.5.0.1, pinned to match .tool-versions.
#
# No Node, no tectonic, no tailwind/esbuild, no PostgreSQL: `mix compile`
# needs none of them, and CI proves the compile path runs off `mix deps.get`
# alone. Add the CI test services (postgres:17, poppler-utils, ffmpeg) here
# later if you also want to offload `mix test`.
FROM hexpm/elixir:1.20.0-erlang-28.5.0.1-debian-bookworm-20260610-slim

# Native deps: vix compiles with make. build-essential provides gcc/make;
# the PRECOMPILED_NIF_AND_LIBVIPS mode below makes vix fetch a prebuilt NIF
# and libvips instead of compiling libvips from source (no libvips-dev needed).
RUN apt-get update -qq \
 && apt-get install -y --no-install-recommends \
      git \
      build-essential \
 && rm -rf /var/lib/apt/lists/*

# Hex + rebar, non-interactive.
RUN mix local.hex --force && mix local.rebar --force

# vix: self-contained precompiled NIF + libvips (matches flake.nix). Avoids
# any from-source libvips build, which a slim image cannot satisfy.
ENV VIX_COMPILATION_MODE=PRECOMPILED_NIF_AND_LIBVIPS

# No WORKDIR: Codespaces clones into /workspaces/<repo> and runs lifecycle
# commands there; hardcoding a path would break on the differently-named fork.