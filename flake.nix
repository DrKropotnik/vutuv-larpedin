{
  description = "Development environment for vutuv";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs { inherit system; };
        vixLibraryPath = pkgs.lib.makeLibraryPath [ pkgs.stdenv.cc.cc.lib ];

        runtimePackages = with pkgs; [
          beamPackages.elixir_1_20
          beamPackages.erlang
          nodejs
          postgresql
          vips # Required for image processing
          pkg-config
          git
          esbuild
          tailwindcss_4
          poppler-utils
          openssl # Vutuv.PdfSign: official OpenSSL CLI for CMS PDF signing
          tectonic # Phase 5b: server-side CV PDF compilation (capability-probed)
          typst # Phase 5b: second first-class CV PDF engine (capability-probed)
          ffmpeg
          util-linux
          coreutils
          findutils
        ] ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [
          inotify-tools # Live-reload file watcher for Linux
        ];

        # Shared between the devShell and the `nix run` wrapper.
        bootstrap = ''
          # Keep Mix and Hex dependencies isolated inside the project directory
          export MIX_HOME="$PWD/.nix-mix"
          export HEX_HOME="$PWD/.nix-hex"
          export PATH="$MIX_HOME/bin:$HEX_HOME/bin:$PATH"
          export ERL_AFLAGS="-kernel shell_history enabled"

          # Use the Nix-provided esbuild/Tailwind binaries instead of
          # downloading a second copy into _build.
          esbuild_path="$(command -v esbuild)"
          tailwind_path="$(command -v tailwindcss)"
          export MIX_ESBUILD_PATH="$esbuild_path"
          export MIX_TAILWIND_PATH="$tailwind_path"

          # Vix ships a prebuilt NIF + libvips; use it rather than compiling
          # from source, and make its libstdc++ dependency discoverable.
          export VIX_COMPILATION_MODE="PRECOMPILED_NIF_AND_LIBVIPS"
          export LD_LIBRARY_PATH="${vixLibraryPath}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

          # Set up a local, project-scoped PostgreSQL instance. PostgreSQL
          # refuses to run as root, so on a root shell (e.g. a NixOS server)
          # run the cluster as `nobody` in /var/tmp.
          if [ "$(id -u)" -eq 0 ]; then
            export PGDATA="''${PGDATA:-/var/tmp/vutuv-pgdata}"
            pg_run() { setpriv --reuid=65534 --regid=65534 --clear-groups -- "$@"; }
          else
            export PGDATA="''${PGDATA:-$PWD/.pgdata}"
            pg_run() { "$@"; }
          fi

          export PGHOST="$PGDATA"
          export PGUSER="postgres"
          export PGDATABASE="postgres"
          export PGPASSWORD="postgres"

          if [ ! -f "$PGDATA/PG_VERSION" ]; then
            echo "Initializing local PostgreSQL database in $PGDATA..."
            if [ -e "$PGDATA" ] && [ "$(id -u)" -eq 0 ]; then
              chown 65534:65534 "$PGDATA" || true
            fi
            pg_run initdb --auth=trust --no-locale --encoding=UTF8 -U "$PGUSER" -D "$PGDATA" >/dev/null
          fi

          if ! pg_run pg_ctl -D "$PGDATA" status >/dev/null 2>&1; then
            echo "Starting local PostgreSQL..."
            pg_run pg_ctl -D "$PGDATA" -l "$PGDATA/postgres.log" -o "-k $PGDATA" -w start >/dev/null
          fi
        '';

        vutuv = pkgs.writeShellApplication {
          name = "vutuv";
          runtimeInputs = runtimePackages;
          text = ''
            cd "''${VUTUV_DIR:-$PWD}"
            if [ ! -f mix.exs ]; then
              echo "error: run from a vutuv checkout (or set VUTUV_DIR)" >&2
              exit 1
            fi

            if [ ! -d deps ] || [ ! -d assets/node_modules ] || [ ! -f priv/static/assets/app.css ]; then
              echo "First-time setup needed. Run: nix develop --command mix setup" >&2
              exit 1
            fi

            # Dual threading by default (user rule, 2026-12-19): this box has
            # 92 logical CPUs and 2 GiB RAM, and a BEAM that spawns one
            # scheduler per core is the memory hog no cgroup around a build
            # can contain. The server (and any compile phx.server triggers)
            # now run +S 2:2; override with ERL_FLAGS=... in the environment
            # when a specific task needs more.
            export ERL_FLAGS="''${ERL_FLAGS:-+S 2:2}"

            # sshd is the lifeline and cannot be made OOM-immune from inside
            # this userns container (kernel denies score-lowering without
            # init-ns CAP_SYS_RESOURCE — verified: systemd 258's own
            # OOMScoreAdjust is silently refused too). The mirror image:
            # raise the server's own score so any global-OOM pick lands here,
            # never on sshd. Raising needs no privilege; the server cold-
            # restarts in ~2 s via `nix run .`. Builds get 500 (see
            # get-vutuv-running.md); sshd stays at the default 0.
            echo 200 > /proc/self/oom_score_adj 2>/dev/null || true

            ${bootstrap}

            # Avoid compiling on start when the build is already up to date.
            # Only an outdated build (new lib/.ex/mix files) or a missing
            # manifest triggers compilation; config edits are loaded at
            # runtime and do not force a full rebuild. Set VUTUV_COMPILE=1
            # to force the normal Mix compile check.
            #
            # VUTUV_DIAGNOSE=1 explains what a start would do — manifest age,
            # stale sources, config files that would be rewound — and exits
            # before compiling anything.
            compile_args=()
            manifest="_build/dev/lib/vutuv/.mix/compile.elixir"
            if [ -n "''${VUTUV_DIAGNOSE:-}" ]; then
              echo "== vutuv build diagnose =="
              if [ -f "$manifest" ]; then
                echo "manifest:      $(stat -c '%y' "$manifest")"
                stale_count="$(find lib mix.exs mix.lock -type f -newer "$manifest" 2>/dev/null | wc -l)"
                if [ "$stale_count" -gt 0 ]; then
                  echo "stale sources: $stale_count (start will compile, incrementally)"
                  find lib mix.exs mix.lock -type f -newer "$manifest" 2>/dev/null | head -5 | sed 's/^/  - /'
                else
                  echo "stale sources: none (start will skip compilation)"
                fi
                newer_config="$(find config -maxdepth 1 -type f -name '*.exs' -newer "$manifest" 2>/dev/null | wc -l)"
                echo "config newer than manifest: $newer_config (rewound below — Mix forces a FULL rebuild when a config mtime exceeds the manifest's recorded config mtime)"
                find config -maxdepth 1 -type f -name '*.exs' -newer "$manifest" 2>/dev/null | sed 's/^/  - /'
              else
                echo "manifest:      MISSING — every start compiles from scratch"
              fi
              echo "VUTUV_COMPILE: ''${VUTUV_COMPILE:-<unset>}"
              exit 0
            fi
            if [ -f "$manifest" ]; then
              # Rewind stale config mtimes — always, not only on the no-compile
              # path. Mix's Elixir compiler forces a full rebuild (deletes
              # every beam) when any config/*.exs is newer than the config mtime
              # the manifest recorded, so restarting after touching both lib/
              # and a config file would otherwise silently trigger the multi-
              # minute full rebuild. Config contents are read at boot regardless
              # of mtime; rewinding only quiets the compile cache. The target is
              # the newest config file that predates the manifest (or one second
              # before it) — what the last compile saw.
              if find config -maxdepth 1 -type f -name '*.exs' -newer "$manifest" -print -quit 2>/dev/null | grep -q .; then
                ref="$(find config -maxdepth 1 -type f -name '*.exs' ! -newer "$manifest" -printf '%T@ %p\n' | sort -n | tail -n1 | cut -d' ' -f2- || true)"
                while IFS= read -r file; do
                  if [ -n "$ref" ]; then
                    touch -r "$ref" "$file"
                  else
                    touch -d "@$(( $(stat -c %Y "$manifest") - 1 ))" "$file"
                  fi
                done < <(find config -maxdepth 1 -type f -name '*.exs' -newer "$manifest")
              fi

              if [ -z "''${VUTUV_COMPILE:-}" ]; then
                stale="$(find lib mix.exs mix.lock -type f -newer "$manifest" -print -quit 2>/dev/null || true)"
                if [ -z "$stale" ]; then
                  compile_args+=(--no-compile)
                fi
              fi
            fi

            # Run detached in the background by default so `nix run` returns
            # to the shell. Server output goes to a log file; pass --logs to
            # follow it, or --foreground (or VUTUV_FOREGROUND=1) to stay
            # attached as before. All other arguments go to `mix phx.server`.
            foreground="''${VUTUV_FOREGROUND:-}"
            if [ "''${VUTUV_DETACH:-1}" = "0" ]; then
              foreground=1
            fi
            follow_logs=""
            log_file="''${VUTUV_LOG_FILE:-$PWD/.nix-run.log}"
            pid_file="$PWD/.nix-run.pid"

            server_args=()
            for arg in "$@"; do
              case "$arg" in
                --foreground|--attach) foreground=1 ;;
                --logs|--follow) follow_logs=1 ;;
                *) server_args+=("$arg") ;;
              esac
            done

            if [ -n "$follow_logs" ]; then
              if [ ! -f "$log_file" ]; then
                echo "No server log yet at $log_file" >&2
                exit 1
              fi
              exec tail -n +1 -f "$log_file"
            fi

            if [ -n "$foreground" ]; then
              echo "Starting vutuv at http://localhost:4000 ..."
              exec mix phx.server "''${compile_args[@]}" "''${server_args[@]}"
            fi

            mkdir -p "$(dirname "$log_file")"
            : > "$log_file"
            setsid mix phx.server "''${compile_args[@]}" "''${server_args[@]}" \
              </dev/null >>"$log_file" 2>&1 &
            server_pid=$!
            printf '%s\n' "$server_pid" > "$pid_file"

            echo "Starting vutuv detached at http://localhost:4000 ..."
            echo "  PID: $server_pid (stop with: kill $server_pid)"
            echo "  Log: $log_file"
            echo "  Follow output: tail -f \"$log_file\" (or: nix run . -- --logs)"
            echo "  Stay attached: nix run . -- --foreground"
          '';
        };
      in
      {
        devShells.default = pkgs.mkShell {
          packages = runtimePackages;

          shellHook = ''
            ${bootstrap}

            # Phase 1 guard (plan item 5): refuse the commands that wipe the
            # incremental build — a full rebuild costs minutes on this box and
            # forces the manifest to be rebuilt from scratch. Interactive
            # shells only: `nix develop --command mix …` execs mix directly
            # and bypasses this function, so the standing rule covers it
            # (docs/DEVELOPERS.md, get-vutuv-running.md: never --force /
            # clean there either). Opt in explicitly with
            # VUTUV_FORCE_REBUILD=1 when a full rebuild is actually wanted.
            mix() {
              for arg in "$@"; do
                if [ "$arg" = "--force" ] || [ "$arg" = "clean" ]; then
                  if [ "''${VUTUV_FORCE_REBUILD:-}" != "1" ]; then
                    echo "mix $*: refusing — a full rebuild needs VUTUV_FORCE_REBUILD=1" >&2
                    return 1
                  fi
                fi
              done
              command mix "$@"
            }

            echo "vutuv Nix environment ready. Run 'mix setup' then 'mix phx.server'."
          '';
        };

        packages.default = vutuv;

        apps.default = {
          type = "app";
          program = "${vutuv}/bin/vutuv";
        };
      }
    );
}
