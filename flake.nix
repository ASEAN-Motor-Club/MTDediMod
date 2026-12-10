{
  description = "MotorTown Dedicated Server Mods";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    fenix = {
      url = "github:nix-community/fenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    ue4ss = {
      type = "git";
      url = "https://github.com/UE4SS-RE/RE-UE4SS.git";
      submodules = false;
      flake = false;
    };

    # xwin 0.7.0 (the version in the nixpkgs pin above) cannot resolve the
    # current Windows SDK manifest: "unable to find x86_64 headers for
    # Win11SDK_10.0.26100". Take a newer xwin from its own pin rather than
    # moving the whole cross toolchain.
    nixpkgs-xwin.url = "github:NixOS/nixpkgs/d4f25a3e562008648d45bcf2d70bcc7422cad84e";

    ue4ss-prebuilt = {
      url = "https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v3.0.1/UE4SS_v3.0.1.zip";
      flake = false;
    };
  };

  outputs = inputs @ {
    flake-parts,
    ue4ss,
    ue4ss-prebuilt,
    fenix,
    ...
  }:
    flake-parts.lib.mkFlake {inherit inputs;} {
      systems = ["x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin"];

      perSystem = {
        system,
        pkgs,
        ...
      }: let
        # === Cross-compilation toolchain (inlined from UE4SSCPPTemplate) ===
        # Configure Rust toolchain with MSVC target support
        rustToolchain = with fenix.packages.${system};
          combine [
            minimal.toolchain
            targets.x86_64-pc-windows-msvc.latest.rust-std
          ];

        # Newer xwin: 0.7.0 chokes on the current SDK manifest.
        xwin = inputs.nixpkgs-xwin.legacyPackages.${system}.xwin;

        # Dependencies required for cross-compilation
        crossCompileBuildInputs = with pkgs; [
          cmake
          ninja
          llvmPackages.clang-unwrapped
          llvmPackages.bintools
          llvmPackages.llvm
          rustToolchain
          # Host C/C++ toolchain: cargo build scripts link with `cc` on the
          # build host even when the final target is Windows/MSVC.
          gcc
          git
          xwin
          openssl
          pkg-config
          libiconv
          python3
          lld
        ];

        # Patched UE4SS source with cross-compile support
        patchedUE4SS = pkgs.stdenv.mkDerivation {
          name = "ue4ss-patched";
          src = ue4ss;

          phases = ["unpackPhase" "patchPhase" "installPhase"];

          patches = [
            ./patches-ue4ss/ue4ss-cross-compile.patch
            ./patches-ue4ss/ue4ss-z7-debug-info.patch
            ./patches-ue4ss/lua-lgc-weak-table-metatable-fix.patch
            ./patches-ue4ss/ue4ss-skip-delegate-properties-in-struct-conversion.patch
            # Backport of upstream PR #1201 (272ce2f8): pending queues +
            # snapshot-before-execute so Lua callbacks cannot invalidate the
            # vector iterators in process_delayed_actions (access violation).
            ./patches-ue4ss/ue4ss-delayed-actions-reentrancy-fix.patch
          ];

          installPhase = ''
            mkdir -p $out
            cp -r . $out

            # Overlay custom proxy generator files
            mkdir -p $out/UE4SS/proxy_generator/exports
            cp ${./proxy_generator/proxy_generator.py} $out/UE4SS/proxy_generator/proxy_generator.py
            cp -r ${./proxy_generator/exports}/* $out/UE4SS/proxy_generator/exports/
          '';
        };

        # Resolve the sccache binary from the environment. Do NOT add nixpkgs'
        # sccache to runtimeInputs: it would shadow mozilla-actions/sccache-action's
        # binary (which carries the Actions Cache v2 credentials). The action
        # exports SCCACHE_PATH as an absolute path and SCCACHE_GHA_ENABLED is
        # set in the workflow env. USE_SCCACHE=0 opts out.
        sccacheEnv = ''
          SCCACHE_BIN="''${SCCACHE_BIN:-}"
          if [ -z "$SCCACHE_BIN" ] && [ "''${USE_SCCACHE:-1}" != "0" ]; then
            SCCACHE_BIN="''${SCCACHE_PATH:-}"
          fi
          if [ -z "$SCCACHE_BIN" ] && [ "''${USE_SCCACHE:-1}" != "0" ]; then
            SCCACHE_BIN="$(command -v sccache 2>/dev/null || true)"
          fi
          if [ -n "$SCCACHE_BIN" ] && [ "''${USE_SCCACHE:-1}" != "0" ]; then
            export SCCACHE_BIN
            # Corrosion's cargo build of patternsleuth and the egui overlay
            # both go through rustc; sccache is a drop-in RUSTC_WRAPPER.
            export RUSTC_WRAPPER="$SCCACHE_BIN"
            echo "sccache enabled: $SCCACHE_BIN (GHA: ''${SCCACHE_GHA_ENABLED:-false})"
          else
            echo "sccache disabled (USE_SCCACHE=''${USE_SCCACHE:-auto})"
          fi
        '';

        # Environment variables for cross-compilation
        crossCompileEnv = ''
          export CLANG_UNWRAPPED_BIN="${pkgs.llvmPackages.clang-unwrapped}/bin/clang"
          export CLANG_CL_UNWRAPPED_BIN="${pkgs.llvmPackages.clang-unwrapped}/bin/clang-cl"
          export UE4SS_SOURCE_DIR="${patchedUE4SS}"
          ${sccacheEnv}
        '';

        # === Mod-specific configuration ===
        modName = "MotorTownMods";
        buildType = "Game__Shipping__Win64";
        proxyPath = "C:\\Windows\\System32\\version.dll";

        # Pre-built Lua binaries (luasocket, luasec/ssl, cjson, etc.)
        luaBinaries = pkgs.fetchzip {
          url = "https://github.com/ASEAN-Motor-Club/MTDediMod/releases/download/v/shared.zip";
          hash = "sha256-GXfXlaHpjBNG/9xP4jUg/OjtZZPmZTvdIG9t4zzXP0E=";
          stripRoot = false;
        };

        # Custom fetch library (native DLL for HTTPS requests)
        fetchLib = pkgs.runCommand "fetch-lib" {} ''
          mkdir -p $out/fetch
          ${pkgs.unzip}/bin/unzip -q ${./deps/fetch.zip} -d $out/
        '';

        # Pre-built UE4SS release binaries (fallback when cross-compile fails)
        ue4ssPrebuilt = pkgs.fetchzip {
          url = "https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v3.0.1/UE4SS_v3.0.1.zip";
          hash = "sha256-QcY8A2ItZXEVzOsaurWvILqKdwjdZWrZea2aG0X2wzI=";
          stripRoot = false;
        };

        # Client-side proxy path
        clientProxyPath = "C:\\Windows\\System32\\dwmapi.dll";
        clientBuildDir = "build-cross-client";

        configureScript = pkgs.writeShellApplication {
          name = "${modName}-configure";
          runtimeInputs = crossCompileBuildInputs;
          text = ''
                          # Setup environment
                          ${crossCompileEnv}
                          export BUILD_TYPE="${buildType}"
                          export UE4SS_PROXY_PATH="${proxyPath}"

                          # Create CMakeLists.txt wrapper
                          cat > CMakeLists.txt <<EOF
            cmake_minimum_required(VERSION 3.22)
            if(POLICY CMP0141)
                cmake_policy(SET CMP0141 NEW)
            endif()
            project(UE4SSWrapper)
            if(NOT UE4SS_SOURCE_DIR)
                set(UE4SS_SOURCE_DIR "$UE4SS_SOURCE_DIR")
            endif()
            add_subdirectory("''${UE4SS_SOURCE_DIR}" RE-UE4SS)
            add_subdirectory("src" ${modName})
            EOF

                          # Run setup script (downloads MSVC headers via xwin and runs cmake -B)
                          ${builtins.readFile ./setup_cross_compile.sh}
          '';
        };

        buildScript = pkgs.writeShellApplication {
          name = "${modName}-build";
          runtimeInputs = crossCompileBuildInputs;
          text = ''
            # Setup environment
            ${crossCompileEnv}

            if [ ! -d "build-cross" ]; then
              echo "Error: build-cross directory not found. Please run 'nix run .#configure' first."
              exit 1
            fi

            # Build
            CORES=$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 1)
            cmake --build build-cross -j"''${NIX_BUILD_CORES:-$CORES}" "$@"

            echo "Build complete. Output in build-cross/${buildType}/"
            echo "PDB symbols generated for crash-dump debugging."

            # Patch PE debug directories (workaround for lld-link bug)
            if command -v python3 >/dev/null 2>&1; then
              for dll in build-cross/${buildType}/bin/*.dll build-cross/${modName}/${modName}.dll; do
                if [ -f "$dll" ]; then
                  python3 "${./tools/patch-pe-debug-dir.py}" "$dll" 2>/dev/null || true
                fi
              done
            fi
          '';
        };

        packageScript = pkgs.writeShellApplication {
          name = "${modName}-package";
          runtimeInputs = with pkgs; [coreutils zip gnused];
          text = ''
                          set -e

                          MOD_NAME="${modName}"
                          BUILD_TYPE="${buildType}"
                          PACKAGE_DIR="package"
                          LUA_SCRIPTS_DIR="./Scripts"
                          SHARED_LUA_DIR="./shared"
                          INCLUDE_SETTINGS="true"
                          ENABLED_TXT_PATH="./enabled.txt"
                          UE4SS_SETTINGS_SRC="${patchedUE4SS}/assets/UE4SS-settings.ini"

                          echo "=========================================="
                          echo "Packaging $MOD_NAME for distribution"
                          echo "=========================================="

                          # Verify build exists
                          if [ ! -d "build-cross" ]; then
                            echo "Error: build-cross directory not found. Please run 'nix run .#build' first."
                            exit 1
                          fi

                          # Find proxy DLL
                          PROXY_DLL=""
                          for proxy in "version.dll" "dwmapi.dll"; do
                            if [ -f "build-cross/$BUILD_TYPE/bin/$proxy" ]; then
                              PROXY_DLL="$proxy"
                              break
                            fi
                          done

                          if [ -z "$PROXY_DLL" ]; then
                            echo "Error: No proxy DLL (version.dll or dwmapi.dll) found in build-cross/$BUILD_TYPE/bin/"
                            exit 1
                          fi

                          # Verify required files exist
                          if [ ! -f "build-cross/$BUILD_TYPE/bin/UE4SS.dll" ]; then
                            echo "Error: UE4SS.dll not found in build-cross/$BUILD_TYPE/bin/"
                            exit 1
                          fi

                          if [ ! -f "build-cross/$MOD_NAME/$MOD_NAME.dll" ]; then
                            echo "Error: $MOD_NAME.dll not found in build-cross/$MOD_NAME/"
                            exit 1
                          fi

                          echo "Found proxy DLL: $PROXY_DLL"
                          echo "Creating package structure..."

                          # Clean and create package directory
                          rm -rf "$PACKAGE_DIR"
                          mkdir -p "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/dlls"

                          # Copy proxy DLL to root (where game .exe is)
                          cp "build-cross/$BUILD_TYPE/bin/$PROXY_DLL" "$PACKAGE_DIR/"
                          echo "✓ Copied $PROXY_DLL"

                          # Copy UE4SS.dll to ue4ss/
                          cp "build-cross/$BUILD_TYPE/bin/UE4SS.dll" "$PACKAGE_DIR/ue4ss/"
                          echo "✓ Copied UE4SS.dll"

                          # Copy mod DLL (renamed to main.dll per UE4SS convention)
                          cp "build-cross/$MOD_NAME/$MOD_NAME.dll" "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/dlls/main.dll"
                          echo "✓ Copied $MOD_NAME.dll -> dlls/main.dll"

                          # Copy Lua scripts
                          if [ -n "$LUA_SCRIPTS_DIR" ] && [ -d "$LUA_SCRIPTS_DIR" ]; then
                            mkdir -p "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/Scripts"
                            cp -r "$LUA_SCRIPTS_DIR"/* "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/Scripts/"
                            SCRIPT_COUNT=$(find "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/Scripts" -name "*.lua" | wc -l)
                            echo "✓ Copied $SCRIPT_COUNT Lua scripts"
                          fi

                          # Copy enabled.txt
                          if [ -n "$ENABLED_TXT_PATH" ] && [ -f "$ENABLED_TXT_PATH" ]; then
                            cp "$ENABLED_TXT_PATH" "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/enabled.txt"
                          else
                            touch "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/enabled.txt"
                          fi
                          echo "✓ Created enabled.txt"

                          # Copy UE4SS settings
                          if [ "$INCLUDE_SETTINGS" = "true" ]; then
                            if [ -f "$UE4SS_SETTINGS_SRC" ]; then
                              cp --no-preserve=mode,ownership "$UE4SS_SETTINGS_SRC" "$PACKAGE_DIR/ue4ss/UE4SS-settings.ini"
                              # Apply production patches (disable console and debug GUI)
                              sed -i 's/^ConsoleEnabled\s*=.*/ConsoleEnabled = 0/' "$PACKAGE_DIR/ue4ss/UE4SS-settings.ini"
                              sed -i 's/^GuiConsoleEnabled\s*=.*/GuiConsoleEnabled = 0/' "$PACKAGE_DIR/ue4ss/UE4SS-settings.ini"
                              sed -i 's/^GuiConsoleVisible\s*=.*/GuiConsoleVisible = 0/' "$PACKAGE_DIR/ue4ss/UE4SS-settings.ini"
                              sed -i 's/^EnableHotReloadSystem\s*=.*/EnableHotReloadSystem = 0/' "$PACKAGE_DIR/ue4ss/UE4SS-settings.ini"
                              echo "✓ Copied and patched UE4SS-settings.ini from upstream"
                            else
                              echo "⚠ Warning: Upstream UE4SS-settings.ini not found at $UE4SS_SETTINGS_SRC"
                            fi
                          fi

                          # Copy shared folder (contains UEHelpers and other Lua utilities)
                          UE4SS_SHARED_SRC="${patchedUE4SS}/assets/Mods/shared"
                          if [ -d "$UE4SS_SHARED_SRC" ]; then
                            cp --no-preserve=mode,ownership -r "$UE4SS_SHARED_SRC" "$PACKAGE_DIR/ue4ss/Mods/"
                            echo "✓ Copied shared folder (UEHelpers, Types.lua, etc.)"
                          else
                            echo "⚠ Warning: shared folder not found at $UE4SS_SHARED_SRC"
                          fi

                          # Copy project-local shared Lua libraries (e.g. MTHelpers)
                          if [ -n "$SHARED_LUA_DIR" ] && [ -d "$SHARED_LUA_DIR" ]; then
                            # Copy contents into the shared folder (next to UEHelpers)
                            cp -r "$SHARED_LUA_DIR"/* "$PACKAGE_DIR/ue4ss/Mods/shared/"
                            echo "✓ Copied project shared Lua libraries from $SHARED_LUA_DIR"
                          fi

                          # Copy pre-built Lua binaries (socket, ssl/luasec, mime, cjson, etc.)
                          if [ -d "${luaBinaries}/shared" ]; then
                            cp --no-preserve=mode,ownership -rn "${luaBinaries}/shared"/* "$PACKAGE_DIR/ue4ss/Mods/shared/" || true
                            echo "✓ Injected Lua binary dependencies (socket, ssl, cjson, etc)"
                          fi

                          # Copy custom fetch library
                          if [ -d "${fetchLib}/fetch" ]; then
                            cp --no-preserve=mode,ownership -rn "${fetchLib}/fetch" "$PACKAGE_DIR/ue4ss/Mods/shared/"
                            echo "✓ Injected fetch library"
                          fi

                          # Create mods.txt
                          echo "$MOD_NAME : 1" > "$PACKAGE_DIR/ue4ss/Mods/mods.txt"
                          echo "✓ Created mods.txt"

                          # Create mods.json
                          cat > "$PACKAGE_DIR/ue4ss/Mods/mods.json" << EOF
            [
                {
                    "mod_name": "$MOD_NAME",
                    "mod_enabled": true
                }
            ]
            EOF
                          echo "✓ Created mods.json"

                          # Extract PDB symbols for crash-dump debugging (not shipped in release zip)
                          SYMBOLS_DIR="symbols"
                          mkdir -p "$SYMBOLS_DIR"
                          for pdb_src in \
                            "build-cross/$MOD_NAME/$MOD_NAME.pdb" \
                            "build-cross/$BUILD_TYPE/bin/UE4SS.pdb" \
                            "build-cross/$BUILD_TYPE/bin/$PROXY_DLL.pdb"
                          do
                            if [ -f "$pdb_src" ]; then
                              cp "$pdb_src" "$SYMBOLS_DIR/"
                              echo "✓ Copied $(basename "$pdb_src") to $SYMBOLS_DIR/"
                            fi
                          done

                          echo ""
                          echo "Package structure:"
                          find "$PACKAGE_DIR" -type f | sort | sed 's/^/  /'

                          # Create zip
                          ZIP_NAME="$MOD_NAME-package.zip"
                          rm -f "$ZIP_NAME"
                          (cd "$PACKAGE_DIR" && zip -r "../$ZIP_NAME" .)

                          echo ""
                          echo "=========================================="
                          echo "✓ Package created: $ZIP_NAME"
                          echo "✓ PDB symbols saved to $SYMBOLS_DIR/"
                          echo "=========================================="
                          echo ""
                          echo "To deploy:"
                          echo "  1. Extract $ZIP_NAME to your game's executable directory"
                          echo "  2. The proxy DLL ($PROXY_DLL) should be next to the game .exe"
                          echo "  3. The ue4ss/ folder should be in the same directory"
                          echo ""
          '';
        };

        # Client-side mod packaging (Lua-only, cross-compiled UE4SS with dwmapi.dll proxy)
        clientModName = "MotorTownClientMod";

        # UE4SS_Signatures for Motor Town (shared between server and client)
        ue4ssSignaturesDir = ./client-signatures;

        configureClientScript = pkgs.writeShellApplication {
          name = "${clientModName}-configure";
          runtimeInputs = crossCompileBuildInputs;
          text = ''
                          # Setup environment
                          ${crossCompileEnv}
                          export BUILD_TYPE="${buildType}"
                          export BUILD_DIR="${clientBuildDir}"
                          export UE4SS_PROXY_PATH="${clientProxyPath}"

                          # Create CMakeLists.txt wrapper (same as server — mod DLL will be built but not packaged)
                          cat > CMakeLists.txt <<EOF
            cmake_minimum_required(VERSION 3.22)
            if(POLICY CMP0141)
                cmake_policy(SET CMP0141 NEW)
            endif()
            project(UE4SSWrapper)
            if(NOT UE4SS_SOURCE_DIR)
                set(UE4SS_SOURCE_DIR "$UE4SS_SOURCE_DIR")
            endif()
            add_subdirectory("''${UE4SS_SOURCE_DIR}" RE-UE4SS)
            add_subdirectory("src" ${modName})
            # Client-only UE4SS C++ mod: the game-thread host for the egui
            # overlay. Deliberately absent from the server wrapper — it binds no
            # ports and registers no server gameplay hooks.
            add_subdirectory("client-src" MotorTownClientMods)
            EOF

                          # Run setup script (downloads MSVC headers via xwin and runs cmake -B)
                          ${builtins.readFile ./setup_cross_compile.sh}
          '';
        };

        buildClientScript = pkgs.writeShellApplication {
          name = "${clientModName}-build";
          runtimeInputs = crossCompileBuildInputs;
          text = ''
            # Setup environment
            ${crossCompileEnv}

            if [ ! -d "${clientBuildDir}" ]; then
              echo "Error: ${clientBuildDir} directory not found. Please run 'nix run .#configure-client' first."
              exit 1
            fi

            # Build
            CORES=$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 1)
            cmake --build "${clientBuildDir}" -j"''${NIX_BUILD_CORES:-$CORES}" "$@"

            echo "Build complete. Output in ${clientBuildDir}/${buildType}/"
            echo "PDB symbols generated for crash-dump debugging."

            # Patch PE debug directories (workaround for lld-link bug)
            if command -v python3 >/dev/null 2>&1; then
              for dll in "${clientBuildDir}"/${buildType}/bin/*.dll "${clientBuildDir}"/${modName}/${modName}.dll "${clientBuildDir}"/MotorTownClientMods/MotorTownClientMods.dll "${clientBuildDir}"/MotorTownClientMods/MotorTownClientModsPlayer.dll; do
                if [ -f "$dll" ]; then
                  python3 "${./tools/patch-pe-debug-dir.py}" "$dll" 2>/dev/null || true
                fi
              done
            fi
          '';
        };

        # Build the Rust egui overlay DLL for the client mod.
        # Uses the xwin cache laid down by configure-client for MSVC libs and
        # lld-link from the cross-compile toolchain. The DLL is optional: a
        # package built without it falls back to the UMG teleport/emote widgets.
        buildOverlayScript = pkgs.writeShellApplication {
          name = "${clientModName}-build-overlay";
          runtimeInputs = crossCompileBuildInputs;
          text = ''
            set -e
            ${sccacheEnv}
            VARIANT="''${1:-admin}"
            case "$VARIANT" in
              admin)  FEATURES=""; TARGET_DIR="$PWD/overlay/target" ;;
              player) FEATURES="--no-default-features"; TARGET_DIR="$PWD/overlay/target-player" ;;
              *) echo "Error: variant must be admin or player"; exit 1 ;;
            esac
            XWIN_CACHE="$(pwd)/.xwin-cache"
            if [ ! -d "$XWIN_CACHE/crt/lib/x86_64" ]; then
              echo "Error: $XWIN_CACHE missing. Run 'nix run .#configure-client' first."
              exit 1
            fi
            export CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER=lld-link
            # cc-rs build scripts (e.g. ring via ureq) look for lib.exe/cl.exe
            # on the MSVC target; point them at the LLVM equivalents so the
            # build never needs a Visual Studio install.
            export AR_x86_64_pc_windows_msvc=llvm-lib
            export CC_x86_64_pc_windows_msvc=clang-cl
            # ring's C sources need the xwin headers too.
            export CFLAGS_x86_64_pc_windows_msvc="/imsvc$XWIN_CACHE/crt/include /imsvc$XWIN_CACHE/sdk/include/ucrt /imsvc$XWIN_CACHE/sdk/include/shared /imsvc$XWIN_CACHE/sdk/include/um /imsvc$XWIN_CACHE/sdk/include/winrt /FIstring.h"
            export RUSTFLAGS="-L native=$XWIN_CACHE/crt/lib/x86_64 -L native=$XWIN_CACHE/sdk/lib/ucrt/x86_64 -L native=$XWIN_CACHE/sdk/lib/um/x86_64"
            cd overlay
            CARGO_TARGET_DIR="$TARGET_DIR" cargo build --release --lib --target x86_64-pc-windows-msvc $FEATURES
            echo "Overlay DLL: $TARGET_DIR/x86_64-pc-windows-msvc/release/mt_overlay.dll ($VARIANT)"
          '';
        };

        packageClientScript = pkgs.writeShellApplication {
          name = "${clientModName}-package";
          runtimeInputs = with pkgs; [coreutils zip gnused gnugrep];
          text = ''
                          set -e

                          MOD_NAME="${clientModName}"
                          # Single source of truth for the version: the VERSION file.
                          VERSION="$(cat ${./VERSION})"
                          VARIANT="''${CLIENT_VARIANT:-admin}"
                          case "$VARIANT" in admin|player) ;; *) echo "Error: CLIENT_VARIANT must be admin or player"; exit 1 ;; esac
                          BUILD_TYPE="${buildType}"
                          BUILD_DIR="${clientBuildDir}"
                          PACKAGE_DIR="package-client-$VARIANT"
                          LUA_SCRIPTS_DIR="./ClientScripts"
                          SHARED_LUA_DIR="./shared"
                          UE4SS_SETTINGS_SRC="${patchedUE4SS}/assets/UE4SS-settings.ini"
                          UE4SS_PREBUILT_DIR="${ue4ssPrebuilt}"

                          echo "=========================================="
                          echo "Packaging $MOD_NAME $VERSION ($VARIANT) for distribution"
                          echo "=========================================="

                          # Verify client scripts exist
                          if [ ! -d "$LUA_SCRIPTS_DIR" ]; then
                            echo "Error: ClientScripts directory not found."
                            exit 1
                          fi

                          # Determine source of C++ binaries
                          USE_PREBUILT=false
                          if [ -d "$BUILD_DIR" ] && [ -f "$BUILD_DIR/$BUILD_TYPE/bin/UE4SS.dll" ]; then
                            echo "Using cross-compiled binaries from $BUILD_DIR"
                          else
                            echo "Cross-compiled binaries not found — using prebuilt UE4SS v3.0.1"
                            USE_PREBUILT=true
                          fi

                          # Find proxy DLL
                          PROXY_DLL=""
                          if [ "$USE_PREBUILT" = "true" ]; then
                            if [ -f "$UE4SS_PREBUILT_DIR/dwmapi.dll" ]; then
                              PROXY_DLL="dwmapi.dll"
                            elif [ -f "$UE4SS_PREBUILT_DIR/version.dll" ]; then
                              PROXY_DLL="version.dll"
                            fi
                          else
                            for proxy in "dwmapi.dll" "version.dll"; do
                              if [ -f "$BUILD_DIR/$BUILD_TYPE/bin/$proxy" ]; then
                                PROXY_DLL="$proxy"
                                break
                              fi
                            done
                          fi

                          if [ -z "$PROXY_DLL" ]; then
                            echo "Error: No proxy DLL found"
                            exit 1
                          fi

                          # Verify UE4SS.dll exists
                          if [ "$USE_PREBUILT" = "true" ]; then
                            if [ ! -f "$UE4SS_PREBUILT_DIR/UE4SS.dll" ]; then
                              echo "Error: UE4SS.dll not found in prebuilt release"
                              exit 1
                            fi
                          else
                            if [ ! -f "$BUILD_DIR/$BUILD_TYPE/bin/UE4SS.dll" ]; then
                              echo "Error: UE4SS.dll not found in $BUILD_DIR/$BUILD_TYPE/bin/"
                              exit 1
                            fi
                          fi

                          echo "Creating package structure..."

                          # Clean and create package directory
                          if [ -d "$PACKAGE_DIR" ]; then
                            chmod -R +w "$PACKAGE_DIR" 2>/dev/null || true
                            rm -rf "$PACKAGE_DIR"
                          fi
                          mkdir -p "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/Scripts"

                          # Copy proxy DLL
                          if [ "$USE_PREBUILT" = "true" ]; then
                            cp "$UE4SS_PREBUILT_DIR/$PROXY_DLL" "$PACKAGE_DIR/"
                            echo "✓ Copied $PROXY_DLL (prebuilt UE4SS v3.0.1)"
                          else
                            cp "$BUILD_DIR/$BUILD_TYPE/bin/$PROXY_DLL" "$PACKAGE_DIR/"
                            echo "✓ Copied $PROXY_DLL (cross-compiled proxy)"
                          fi

                          # Copy UE4SS.dll
                          if [ "$USE_PREBUILT" = "true" ]; then
                            cp "$UE4SS_PREBUILT_DIR/UE4SS.dll" "$PACKAGE_DIR/ue4ss/"
                            echo "✓ Copied UE4SS.dll (prebuilt v3.0.1)"
                          else
                            cp "$BUILD_DIR/$BUILD_TYPE/bin/UE4SS.dll" "$PACKAGE_DIR/ue4ss/"
                            echo "✓ Copied UE4SS.dll (cross-compiled)"
                          fi

                          # Copy UE4SS settings (patched for client use)
                          if [ -f "$UE4SS_SETTINGS_SRC" ]; then
                            cp --no-preserve=mode,ownership "$UE4SS_SETTINGS_SRC" "$PACKAGE_DIR/ue4ss/UE4SS-settings.ini"
                            sed -i 's/^ConsoleEnabled\s*=.*/ConsoleEnabled = 1/' "$PACKAGE_DIR/ue4ss/UE4SS-settings.ini"
                            sed -i 's/^GuiConsoleEnabled\s*=.*/GuiConsoleEnabled = 1/' "$PACKAGE_DIR/ue4ss/UE4SS-settings.ini"
                            sed -i 's/^GuiConsoleVisible\s*=.*/GuiConsoleVisible = 0/' "$PACKAGE_DIR/ue4ss/UE4SS-settings.ini"
                            sed -i 's/^EnableHotReloadSystem\s*=.*/EnableHotReloadSystem = 1/' "$PACKAGE_DIR/ue4ss/UE4SS-settings.ini"
                            echo "✓ Copied and patched UE4SS-settings.ini for client (hot reload enabled)"
                          elif [ -f "$UE4SS_PREBUILT_DIR/UE4SS-settings.ini" ]; then
                            cp --no-preserve=mode,ownership "$UE4SS_PREBUILT_DIR/UE4SS-settings.ini" "$PACKAGE_DIR/ue4ss/UE4SS-settings.ini"
                            sed -i 's/^ConsoleEnabled\s*=.*/ConsoleEnabled = 1/' "$PACKAGE_DIR/ue4ss/UE4SS-settings.ini"
                            sed -i 's/^GuiConsoleEnabled\s*=.*/GuiConsoleEnabled = 1/' "$PACKAGE_DIR/ue4ss/UE4SS-settings.ini"
                            sed -i 's/^GuiConsoleVisible\s*=.*/GuiConsoleVisible = 0/' "$PACKAGE_DIR/ue4ss/UE4SS-settings.ini"
                            sed -i 's/^EnableHotReloadSystem\s*=.*/EnableHotReloadSystem = 1/' "$PACKAGE_DIR/ue4ss/UE4SS-settings.ini"
                            echo "✓ Copied and patched UE4SS-settings.ini from prebuilt (hot reload enabled)"
                          else
                            echo "⚠ Warning: UE4SS-settings.ini not found"
                          fi

                          # Copy UE4SS_Signatures for Motor Town
                          if [ -d "${ue4ssSignaturesDir}" ]; then
                            cp -r "${ue4ssSignaturesDir}" "$PACKAGE_DIR/ue4ss/UE4SS_Signatures"
                            echo "✓ Copied UE4SS_Signatures"
                          else
                            echo "⚠ Warning: UE4SS_Signatures not found at ${ue4ssSignaturesDir}"
                          fi

                          # Copy client Lua scripts
                          cp -r "$LUA_SCRIPTS_DIR"/* "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/Scripts/"
                          rm -f "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/Scripts/enabled.txt"
                          SCRIPT_COUNT=$(find "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/Scripts" -name "*.lua" | wc -l)
                          echo "✓ Copied $SCRIPT_COUNT client Lua scripts"

                          # Build-time variant switch. Player packages never carry
                          # admin shortcut/command/bridge sources; shared modules are
                          # replaced with player-only implementations.
                          SCRIPTS_OUT="$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/Scripts"
                          ADMIN_ONLY="Shortcuts.lua Commands.lua OverlayBridge.lua VehicleManager.lua IntegrityChecker.lua RaceCam"
                          PLAYER_ABSENT="VehicleManager.lua IntegrityChecker.lua RaceCam"
                          PLAYER_REPLACED="Shortcuts.lua Commands.lua OverlayBridge.lua"
                          PLAYER_VARIANT_DIR="${./ClientScripts/variants/player}"
                          if [ "$VARIANT" = "player" ]; then
                            for f in $ADMIN_ONLY; do rm -rf "''${SCRIPTS_OUT:?}/$f"; done
                            cp "${./ClientScripts/variants/player/Shortcuts.lua}" "$SCRIPTS_OUT/Shortcuts.lua"
                            cp "${./ClientScripts/variants/player/Commands.lua}" "$SCRIPTS_OUT/Commands.lua"
                            cp "${./ClientScripts/variants/player/OverlayBridge.lua}" "$SCRIPTS_OUT/OverlayBridge.lua"
                          else
                            mkdir -p "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/racecam"
                            printf '%s\n' \
                              'AMC RaceCam runtime data folder (Admin build only).' \
                              'Place racecam_token.txt, optional racecam_bind.txt, active_plan.txt, and' \
                              'generated plan_<track>.lua / route_<track>.lua files here.' \
                              'See docs/RACECAM_MANUAL.md for full installation and operator instructions.' \
                              > "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/racecam/README.txt"

                            # Drop-zone for ad-hoc events: any event / route /
                            # plan .json dropped here appears in the panel's
                            # "Dropped Files" list (or save as drop_event.json).
                            mkdir -p "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/racecam/inbox"
                            printf '%s\n' \
                              'Drop any event / route / plan .json file here (or save it as racecam/drop_event.json)' \
                              'to load it in 1 click from the RaceCam panel (Ctrl+Shift+F10 -> Open Panel).' \
                              > "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/racecam/inbox/README.txt"
                          fi
                          # The 1-click installer is admin tooling: ship it in
                          # the admin zip root only, never in the player zip.
                          if [ "$VARIANT" = "admin" ]; then
                            cp "${./tools/Install-AMCAdminMod.ps1}" "$PACKAGE_DIR/Install-AMCAdminMod.ps1"
                            cp "${./tools/Install-AMCAdminMod.bat}" "$PACKAGE_DIR/Install-AMCAdminMod.bat"
                            echo "✓ Bundled 1-click admin installer"
                          fi
                          # Player sources are build inputs, never shipped as a subtree.
                          rm -rf "$SCRIPTS_OUT/variants"

                          # Generated, not hand-edited: Statics.lua reads version and
                          # the admin build guard from here.
                          if [ "$VARIANT" = "admin" ]; then ADMIN_FLAG=true; else ADMIN_FLAG=false; fi
                          cat > "$SCRIPTS_OUT/BuildConfig.lua" <<EOF
            -- Generated by package-client from VERSION; do not edit.
            return {
                version = "$VERSION",
                variant = "$VARIANT",
                admin = $ADMIN_FLAG,
            }
            EOF

                          # Static guard: fail the build if admin code leaked into
                          # the player package.
                          if [ "$VARIANT" = "player" ]; then
                            # Admin-only modules must not be present at all.
                            for f in $PLAYER_ABSENT; do
                              if [ -e "$SCRIPTS_OUT/$f" ]; then
                                echo "Error: admin file $f leaked into player package"; exit 1
                              fi
                            done
                            # These three are deliberately replaced by player variants;
                            # require byte-identical copies of the player sources.
                            for f in $PLAYER_REPLACED; do
                              if ! cmp -s "$SCRIPTS_OUT/$f" "$PLAYER_VARIANT_DIR/$f"; then
                                echo "Error: player file $f is not the player variant"; exit 1
                              fi
                            done
                            if grep -rEq 'ImpulseAimed|DespawnAimed|ServerApplyImpact|SetImpulseMode|adminpanel|racecam_token' "$SCRIPTS_OUT"; then
                              echo "Error: admin symbols leaked into player package"; exit 1
                            fi
                          fi

                          # Optional egui overlay DLL (Rust). Built with
                          # 'nix run .#build-overlay'. Without it the Lua bridge
                          # falls back to the UMG teleport/emote widgets.
                          OVERLAY_TARGET_DIR="overlay/target"
                          if [ "$VARIANT" = "player" ]; then OVERLAY_TARGET_DIR="overlay/target-player"; fi
                          OVERLAY_DLL="$OVERLAY_TARGET_DIR/x86_64-pc-windows-msvc/release/mt_overlay.dll"
                          if [ -f "$OVERLAY_DLL" ]; then
                            mkdir -p "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/overlay"
                            cp "$OVERLAY_DLL" "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/overlay/"
                            echo "✓ Copied egui overlay DLL (mt_overlay.dll)"
                          else
                            echo "⚠ egui overlay DLL not built - package will use the UMG widgets. Run 'nix run .#build-overlay' first."
                          fi

                          # C++ host mod: owns the game-thread command queue, hands
                          # the overlay its function table and runs each command on
                          # the engine tick. The admin package ships the build with
                          # MT_CLIENT_ADMIN (chat + aimed actions); the player
                          # package ships the build with those compiled out.
                          MTCLIENT_TARGET="MotorTownClientMods"
                          if [ "$VARIANT" = "player" ]; then MTCLIENT_TARGET="MotorTownClientModsPlayer"; fi
                          # Both targets are declared in client-src/CMakeLists.txt, so
                          # they link into that directory (the add_subdirectory binary
                          # dir) — not one dir per target name.
                          MTCLIENT_DLL="$BUILD_DIR/MotorTownClientMods/$MTCLIENT_TARGET.dll"
                          if [ -f "$MTCLIENT_DLL" ]; then
                            mkdir -p "$PACKAGE_DIR/ue4ss/Mods/MotorTownClientMods/dlls"
                            cp "$MTCLIENT_DLL" "$PACKAGE_DIR/ue4ss/Mods/MotorTownClientMods/dlls/main.dll"
                            touch "$PACKAGE_DIR/ue4ss/Mods/MotorTownClientMods/enabled.txt"
                            echo "✓ Copied client C++ host mod ($MTCLIENT_TARGET -> dlls/main.dll)"
                          else
                            echo "⚠ client C++ host mod not built ($MTCLIENT_DLL) - overlay stays Lua-driven"
                          fi

                          # Copy enabled.txt
                          if [ -f "$LUA_SCRIPTS_DIR/enabled.txt" ]; then
                            cp "$LUA_SCRIPTS_DIR/enabled.txt" "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/enabled.txt"
                          else
                            touch "$PACKAGE_DIR/ue4ss/Mods/$MOD_NAME/enabled.txt"
                          fi
                          echo "✓ Created enabled.txt"

                          # Copy shared folder (UEHelpers from upstream UE4SS)
                          UE4SS_SHARED_SRC="${patchedUE4SS}/assets/Mods/shared"
                          if [ -d "$UE4SS_SHARED_SRC" ]; then
                            cp --no-preserve=mode,ownership -r "$UE4SS_SHARED_SRC" "$PACKAGE_DIR/ue4ss/Mods/"
                            echo "✓ Copied shared folder (UEHelpers, Types.lua, etc.)"
                          elif [ -d "$UE4SS_PREBUILT_DIR/Mods/shared" ]; then
                            cp --no-preserve=mode,ownership -r "$UE4SS_PREBUILT_DIR/Mods/shared" "$PACKAGE_DIR/ue4ss/Mods/"
                            echo "✓ Copied shared folder from prebuilt (UEHelpers, Types.lua, etc.)"
                          fi

                          # Copy project-local shared Lua libraries (MTHelpers)
                          if [ -d "$SHARED_LUA_DIR" ]; then
                            cp -r "$SHARED_LUA_DIR"/* "$PACKAGE_DIR/ue4ss/Mods/shared/"
                            echo "✓ Copied project shared Lua libraries"
                          fi

                          # Copy pre-built Lua binaries (socket, ssl/luasec, mime, cjson, etc.)
                          if [ -d "${luaBinaries}/shared" ]; then
                            cp --no-preserve=mode,ownership -rn "${luaBinaries}/shared"/* "$PACKAGE_DIR/ue4ss/Mods/shared/" || true
                            echo "✓ Injected Lua binary dependencies (socket, ssl, cjson, etc)"
                          fi

                          # Copy custom fetch library
                          if [ -d "${fetchLib}/fetch" ]; then
                            cp --no-preserve=mode,ownership -rn "${fetchLib}/fetch" "$PACKAGE_DIR/ue4ss/Mods/shared/"
                            echo "✓ Injected fetch library"
                          fi

                          # Create mods.txt
                          cat > "$PACKAGE_DIR/ue4ss/Mods/mods.txt" << MODSTXT
            MotorTownClientMods : 1
            $MOD_NAME : 1
            BPML_GenericFunctions : 1
            BPModLoaderMod : 1
            MODSTXT
                          echo "✓ Created mods.txt"

                          # Copy BPModLoaderMod and BPML_GenericFunctions from UE4SS source
                          UE4SS_RELEASE_MODS="${patchedUE4SS}/assets/Mods"
                          if [ -d "$UE4SS_RELEASE_MODS/BPModLoaderMod" ]; then
                            cp --no-preserve=mode,ownership -r "$UE4SS_RELEASE_MODS/BPModLoaderMod" "$PACKAGE_DIR/ue4ss/Mods/"
                            touch "$PACKAGE_DIR/ue4ss/Mods/BPModLoaderMod/enabled.txt"
                            echo "✓ Copied BPModLoaderMod (prebuilt)"
                          else
                            echo "⚠ Warning: BPModLoaderMod not found"
                          fi
                          if [ -d "$UE4SS_RELEASE_MODS/BPML_GenericFunctions" ]; then
                            cp --no-preserve=mode,ownership -r "$UE4SS_RELEASE_MODS/BPML_GenericFunctions" "$PACKAGE_DIR/ue4ss/Mods/"
                            touch "$PACKAGE_DIR/ue4ss/Mods/BPML_GenericFunctions/enabled.txt"
                            echo "✓ Copied BPML_GenericFunctions (prebuilt)"
                          else
                            echo "⚠ Warning: BPML_GenericFunctions not found"
                          fi

                          # Create mods.json
                          cat > "$PACKAGE_DIR/ue4ss/Mods/mods.json" << EOF
            [
                {
                    "mod_name": "MotorTownClientMods",
                    "mod_enabled": true
                },
                {
                    "mod_name": "$MOD_NAME",
                    "mod_enabled": true
                },
                {
                    "mod_name": "BPML_GenericFunctions",
                    "mod_enabled": true
                },
                {
                    "mod_name": "BPModLoaderMod",
                    "mod_enabled": true
                }
            ]
            EOF
                          echo "✓ Created mods.json"

                          # Extract PDB symbols for crash-dump debugging (not shipped in release zip)
                          SYMBOLS_DIR="symbols-client"
                          mkdir -p "$SYMBOLS_DIR"
                          for pdb_src in \
                            "$BUILD_DIR/$BUILD_TYPE/bin/UE4SS.pdb" \
                            "$BUILD_DIR/$BUILD_TYPE/bin/$PROXY_DLL.pdb" \
                            "${clientBuildDir}/${modName}/${modName}.pdb" \
                            "$BUILD_DIR/MotorTownClientMods/MotorTownClientMods.pdb" \
                            "$BUILD_DIR/MotorTownClientMods/MotorTownClientModsPlayer.pdb"
                          do
                            if [ -f "$pdb_src" ]; then
                              cp "$pdb_src" "$SYMBOLS_DIR/"
                              echo "✓ Copied $(basename "$pdb_src") to $SYMBOLS_DIR/"
                            fi
                          done

                          echo ""
                          echo "Package structure:"
                          find "$PACKAGE_DIR" -type f | sort | sed 's/^/  /'

                          # Create zip. Local/dev builds carry the git short sha and
                          # a UTC timestamp so artifacts from different trees never
                          # collide: <name>-<ver>-dev.<sha>.<YYYYMMDD-HHMM>. CI leaves
                          # MT_DEV_LABEL unset, so releases stay <name>-<ver>-<variant>.
                          ZIP_LABEL="$VERSION"
                          if [ -n "''${MT_DEV_LABEL:-}" ]; then
                            ZIP_LABEL="$VERSION-dev.$MT_DEV_LABEL"
                          fi
                          ZIP_NAME="$MOD_NAME-$ZIP_LABEL-$VARIANT.zip"
                          rm -f "$ZIP_NAME"
                          (cd "$PACKAGE_DIR" && zip -r "../$ZIP_NAME" .)

                          echo ""
                          echo "=========================================="
                          echo "✓ Package created: $ZIP_NAME"
                          echo "✓ PDB symbols saved to $SYMBOLS_DIR/"
                          echo "=========================================="
                          echo ""
                          echo "To install:"
                          echo "  1. Extract $ZIP_NAME to your Motor Town game directory"
                          echo "     (e.g. .../MotorTown/Binaries/Win64/)"
                          echo "  2. The $PROXY_DLL should be next to MotorTown-Win64-Shipping.exe"
                          echo "  3. The ue4ss/ folder should be in the same directory"
                          echo ""
          '';
        };

        # One command builds both distributable variants. Version and file
        # names come from VERSION via packageClientScript, not from a git tag.
        packageAllClientScript = pkgs.writeShellApplication {
          name = "${clientModName}-package-all";
          runtimeInputs = with pkgs; [coreutils];
          text = ''
            set -e
            for variant in admin player; do
              echo "=== packaging $variant client ==="
              CLIENT_VARIANT="$variant" ${packageClientScript}/bin/${clientModName}-package
            done
            if [ -n "''${MT_DEV_LABEL:-}" ]; then
              echo "Built: ${clientModName}-$(cat ${./VERSION})-dev.$MT_DEV_LABEL-admin.zip"
              echo "Built: ${clientModName}-$(cat ${./VERSION})-dev.$MT_DEV_LABEL-player.zip"
            else
              echo "Built: ${clientModName}-$(cat ${./VERSION})-admin.zip"
              echo "Built: ${clientModName}-$(cat ${./VERSION})-player.zip"
            fi
          '';
        };
      in {
        # Development shell with all cross-compile tools
        devShells.default = pkgs.mkShell {
          buildInputs =
            crossCompileBuildInputs
            ++ (with pkgs; [
              gh
              lldb
              lua-language-server
              lua5_4
              lua54Packages.busted
              lua54Packages.luasocket
            ]);
          shellHook = ''
            echo "UE4SS Cross-Compile Environment loaded."
            ${crossCompileEnv}
            echo "UE4SS source at: $UE4SS_SOURCE_DIR"

            # Create symlink to UE4SS types for Lua IntelliSense
            if [ -n "$UE4SS_SOURCE_DIR" ] && [ -d "$UE4SS_SOURCE_DIR/assets/Mods/shared" ]; then
              mkdir -p types
              ln -sfn "$UE4SS_SOURCE_DIR/assets/Mods/shared" types/ue4ss
              echo "Created types/ue4ss symlink for Lua IntelliSense"
            fi
          '';
        };

        # Configure script
        apps.configure = {
          type = "app";
          program = "${configureScript}/bin/${modName}-configure";
        };

        # Build script
        apps.build = {
          type = "app";
          program = "${buildScript}/bin/${modName}-build";
        };

        # Package script - creates deployable zip
        apps.package = {
          type = "app";
          program = "${packageScript}/bin/${modName}-package";
        };

        # Client mod configure script (cross-compiles UE4SS with dwmapi.dll proxy)
        apps.configure-client = {
          type = "app";
          program = "${configureClientScript}/bin/${clientModName}-configure";
        };

        # Client mod build script
        apps.build-client = {
          type = "app";
          program = "${buildClientScript}/bin/${clientModName}-build";
        };

        # Build the Rust egui overlay DLL (requires configure-client first)
        apps.build-overlay = {
          type = "app";
          program = "${buildOverlayScript}/bin/${clientModName}-build-overlay";
        };

        # Client mod package script - creates client-side Lua-only zip
        apps.package-client = {
          type = "app";
          program = "${packageClientScript}/bin/${clientModName}-package";
        };

        # One command: both admin and player zips.
        apps.package-client-all = {
          type = "app";
          program = "${packageAllClientScript}/bin/${clientModName}-package-all";
        };

        # Dev packaging: same build, but zip names carry the git short sha and a
        # UTC timestamp so two trees never produce the same artifact name:
        #   MotorTownClientMod-<ver>-dev.<sha>.<YYYYMMDD-HHMM>-<variant>.zip
        # Releases go through package-client-all (CI leaves MT_DEV_LABEL unset).
        apps.package-client-all-dev = {
          type = "app";
          program = "${pkgs.writeShellApplication {
            name = "${clientModName}-package-all-dev";
            runtimeInputs = with pkgs; [coreutils git];
            text = ''
              set -e
              MT_DEV_LABEL="$(git rev-parse --short HEAD 2>/dev/null || echo nogit).$(date -u +%Y%m%d-%H%M)"
              export MT_DEV_LABEL
              echo "dev label: $MT_DEV_LABEL"
              exec ${packageAllClientScript}/bin/${clientModName}-package-all
            '';
          }}/bin/${clientModName}-package-all-dev";
        };

        # pak-manager: rebuild ModManager_P.pak from freshly cooked bp_assets/
        apps.pack-manager = {
          type = "app";
          program = "${pkgs.writeShellApplication {
            name = "pack-manager";
            runtimeInputs = [];
            text = ''
              REPAK="$HOME/repak/target/release/repak"

              ASSETS="$PWD/bp_assets"
              PAK_OUT="$HOME/mt-pak-extract/ModManager.pak"
              STAGE="$(mktemp -d)"

              echo "Staging assets from $ASSETS..."
              mkdir -p "$STAGE/MotorTown/Content/Mods/ModManager"
              for f in ModActor.uasset ModActor.uexp WBP_ModManager.uasset WBP_ModManager.uexp WBP_ModManagerEntry.uasset WBP_ModManagerEntry.uexp; do
                if [ -f "$ASSETS/$f" ]; then
                  cp "$ASSETS/$f" "$STAGE/MotorTown/Content/Mods/ModManager/"
                  echo "  ✓ $f"
                else
                  echo "  ⚠ Missing: $ASSETS/$f"
                fi
              done

              rm -f "$PAK_OUT"
              "$REPAK" pack --version V11 "$STAGE" "$PAK_OUT"
              rm -rf "$STAGE"
              echo "✓ Built: $PAK_OUT ($(du -sh "$PAK_OUT" | cut -f1))"
            '';
          }}/bin/pack-manager";
        };

        # Crash-dump analyzer: runs LLDB against a Windows minidump using locally-built PDBs
        apps.analyze-crash = {
          type = "app";
          program = "${pkgs.writeShellApplication {
            name = "analyze-crash";
            runtimeInputs = [pkgs.lldb];
            text = ''
              DMP="''${1:-}"
              if [ -z "$DMP" ]; then
                echo "Usage: nix run .#analyze-crash -- <path/to/crash.dmp>"
                echo ""
                echo "Prerequisites:"
                echo "  1. Run 'nix run .#build' and 'nix run .#package' first to generate PDB symbols."
                echo "  2. Symbols are collected in ./symbols/ (not shipped in release zips)."
                echo ""
                echo "For the best stack traces, install minidump-stackwalk:"
                echo "  cargo install minidump-stackwalk dump_syms"
                exit 1
              fi

              if [ ! -f "$DMP" ]; then
                echo "Error: dump file not found: $DMP"
                exit 1
              fi

              MOD_DLL="build-cross/${modName}/${modName}.dll"
              MOD_PDB="symbols/${modName}.pdb"

              LLDB_ARGS=(-c "$DMP")
              if [ -f "$MOD_DLL" ]; then
                LLDB_ARGS+=(-o "target modules add $MOD_DLL")
              fi
              if [ -f "$MOD_PDB" ]; then
                LLDB_ARGS+=(-o "target symbols add $MOD_PDB")
              fi
              if [ -f "symbols/UE4SS.pdb" ]; then
                LLDB_ARGS+=(-o "target symbols add symbols/UE4SS.pdb")
              fi

              LLDB_ARGS+=(-o "thread backtrace all" -o "quit")

              echo "Opening $DMP with LLDB..."
              lldb "''${LLDB_ARGS[@]}"
            '';
          }}/bin/analyze-crash";
        };

        # Archive PDB symbols so old crash dumps can be matched to their exact build
        apps.archive-symbols = {
          type = "app";
          program = "${pkgs.writeShellApplication {
            name = "archive-symbols";
            runtimeInputs = [pkgs.coreutils pkgs.gitMinimal];
            text = ''
              # Derive archive tag from current git tag, or fallback to short rev
              TAG=$(git describe --tags --exact-match 2>/dev/null || echo "dev-$(git rev-parse --short HEAD)")
              ARCHIVE_DIR="symbols-archive/$TAG"

              mkdir -p "$ARCHIVE_DIR"

              # Copy server symbols
              if [ -d "symbols" ]; then
                cp -r symbols/* "$ARCHIVE_DIR/" 2>/dev/null || true
                echo "✓ Archived server symbols -> $ARCHIVE_DIR/"
              fi

              # Copy client symbols
              if [ -d "symbols-client" ]; then
                cp -r symbols-client/* "$ARCHIVE_DIR/" 2>/dev/null || true
                echo "✓ Archived client symbols -> $ARCHIVE_DIR/"
              fi

              # Also record the exact git revision for traceability
              git rev-parse HEAD > "$ARCHIVE_DIR/BUILD_REVISION.txt"
              echo "$TAG" > "$ARCHIVE_DIR/BUILD_TAG.txt"

              echo ""
              echo "=========================================="
              echo "✓ Symbols archived: $ARCHIVE_DIR"
              echo "=========================================="
              echo ""
              echo "When a crash dump arrives, use the matching tag:"
              echo "  nix run .#analyze-crash -- /path/to/crash.dmp"
              echo ""
              echo "Or with minidump-stackwalk:"
              echo "  dump_syms $ARCHIVE_DIR/${modName}.pdb > ${modName}.sym"
              echo "  minidump-stackwalk crash.dmp --symbols-path ./symbols"
            '';
          }}/bin/archive-symbols";
        };

        # Default to build
        apps.default = {
          type = "app";
          program = "${buildScript}/bin/${modName}-build";
        };
      };
    };
}
