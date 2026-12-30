{
  description = "Logos phi_monero_wallet_ui — send and receive Monero; balances, history, a reviewed send. Holds no key material.";

  inputs = {
    logos-module-builder.url = "github:logos-co/logos-module-builder";
    phi_monero_wallet_backend = {
      url = "github:marclawclaw/logos-monero-wallet-backend/5d6f2ca6f61d59fdcb7b972843d8307ef719ba10";
      inputs.logos-module-builder.follows = "logos-module-builder";
    };
    phi_monero_wallet_core_module.follows = "phi_monero_wallet_backend/phi_monero_wallet_core_module";
    monero_node_module.follows = "phi_monero_wallet_backend/monero_node_module";
    # contracts/intents.lidl, for the backend's modules().bind_intents(): the
    # file only, so nothing of intents_module is built or bundled.
    logos-intents-module = {
      url = "github:logos-co/logos-intents-module";
      inputs.logos-module-builder.follows = "logos-module-builder";
    };
  };

  outputs = inputs@{ self, logos-module-builder, logos-intents-module, ... }:
    let
      module = logos-module-builder.lib.mkLogosQmlModule {
        src = ./.;
        configFile = ./metadata.json;
        flakeInputs = inputs;
      };

      # An app whose backend asks for this app's intents through intents_module,
      # for tests/intents.mjs. Not shipped.
      probe = logos-module-builder.lib.mkLogosQmlModule {
        src = ./tests/fixtures/intent-probe;
        configFile = ./tests/fixtures/intent-probe/metadata.json;
        flakeInputs = { inherit logos-module-builder logos-intents-module; };
      };

      # An app providing the two intents this app's backend asks for, answering from
      # deliver() as tests/intents.mjs sets it. Not shipped.
      provider = logos-module-builder.lib.mkLogosQmlModule {
        src = ./tests/fixtures/intent-provider;
        configFile = ./tests/fixtures/intent-provider/metadata.json;
        flakeInputs = { inherit logos-module-builder logos-intents-module; };
      };

      # monero_node_module's own dependency. Its flake publishes `packages` only, no `config`,
      # so the builder's runners never find tor_module and Basecamp blocks the app as "not
      # installed"; it is handed to Basecamp here, as the node module's lock pins it: its
      # portable build to the portable runner, as a portable Basecamp loads nothing else.
      nodeDeps = system: portable:
        let n = inputs.monero_node_module.inputs;
        in builtins.concatStringsSep " " (map (d: "--dep-package ${d}") [
          "tor_module=${n.tor_module.packages.${system}.${if portable then "lgx-portable" else "lgx"}}"
        ]);

      # The runners with that dependency: `nix run`, `.#ui-tests`, `.#ui-dev` and
      # `.#ui-dev-portable`. `nix run .#ui-tests` also opens the probe and the provider beside the
      # app. Every request opens only just after a click in the asking app's screen, as for an app
      # that doesn't ship with Basecamp (standalone mode counts the apps as ones that do):
      # tests/intents.mjs clicks.
      runners = system:
        let
          pkgs = logos-module-builder.inputs.nixpkgs.legacyPackages.${system};
          apps = module.apps.${system};
          dev = module.packages.${system};
          wrap = name: program: extra: portable: pkgs.writeShellScript name ''
            exec ${program} ${extra} ${nodeDeps system portable} "$@"
          '';
          bin = name: program: portable: pkgs.writeShellScriptBin name ''
            exec ${program} ${nodeDeps system portable} "$@"
          '';
        in {
          default = wrap "monero-wallet-ui" apps.default.program "" false;
          ui-tests = wrap "monero-wallet-ui-tests" apps.ui-tests.program
            "--module ${probe.packages.${system}.install} --module ${provider.packages.${system}.install} --intents-attention interactive"
            false;
          ui-dev = bin "run-logos-standalone-ui" "${dev.ui-dev}/bin/run-logos-standalone-ui" false;
          ui-dev-portable = bin "run-logos-standalone-ui-portable"
            "${dev.ui-dev-portable}/bin/run-logos-standalone-ui-portable" true;
        };

      # Each runner hands Basecamp tor_module, the portable build to the portable one. Read from
      # the scripts' text, so nothing is built.
      runnersCheck = system:
        let
          pkgs = logos-module-builder.inputs.nixpkgs.legacyPackages.${system};
          tor = inputs.monero_node_module.inputs.tor_module.packages.${system};
          plain = builtins.unsafeDiscardStringContext;
          missing = builtins.filter (r: !(pkgs.lib.hasInfix "--dep-package tor_module=${plain r.lgx.outPath}" (plain r.script.text))) [
            { name = "default"; script = (runners system).default; lgx = tor.lgx; }
            { name = "ui-tests"; script = (runners system).ui-tests; lgx = tor.lgx; }
            { name = "ui-dev"; script = self.packages.${system}.ui-dev; lgx = tor.lgx; }
            { name = "ui-dev-portable"; script = self.packages.${system}.ui-dev-portable; lgx = tor.lgx-portable; }
          ];
        in pkgs.runCommand "monero-wallet-ui-runners" { } (
          if missing == [ ] then ''
            echo "PASS: every runner hands Basecamp tor_module, the portable one its portable build"
            touch $out
          '' else ''
            echo "FAIL: these runners don't hand Basecamp tor_module as built for them: ${toString (map (r: r.name) missing)}"
            exit 1
          '');

      # The backend's slots and deliveries end to end, against a fake phi_monero_wallet_backend and
      # intents_module (tests/backend).
      backendTest = system:
        let pkgs = logos-module-builder.inputs.nixpkgs.legacyPackages.${system};
        in pkgs.stdenv.mkDerivation {
          name = "monero-wallet-ui-backend-test";
          src = pkgs.lib.fileset.toSource {
            root = ./.;
            fileset = pkgs.lib.fileset.unions [ ./src ./tests/backend ./tests/access_end_test.cpp ];
          };
          nativeBuildInputs = [ pkgs.cmake pkgs.qt6.qtbase pkgs.qt6.qtremoteobjects ];
          buildInputs = [ pkgs.qt6.qtbase pkgs.qt6.qtremoteobjects ];
          dontWrapQtApps = true;
          cmakeDir = "../tests/backend";
          cmakeFlags = [ "-DLOGOS_SDK_INCLUDE=${logos-module-builder.inputs.logos-cpp-sdk}/cpp" ];
          doCheck = true;
          checkPhase = "./access_end_test && ./backend_test";
          installPhase = "touch $out";
        };

      # The seven intents through intents_module: the backend module takes deliveries (the glue
      # refuses them all when the backend class has no deliver()), and its own metadata.json,
      # which intents_module reads, provides them and uses the two it asks for. The view asks
      # for and answers none (ci/no-qml-intents.sh).
      intentProvider = system:
        let
          pkgs = logos-module-builder.inputs.nixpkgs.legacyPackages.${system};
          lm = logos-module-builder.inputs.logos-module.packages.${system}.default;
          app = module.packages.${system}.default;
          ext = if pkgs.stdenv.hostPlatform.isDarwin then "dylib" else "so";
        in pkgs.runCommand "monero-wallet-ui-intent-provider" { nativeBuildInputs = [ pkgs.jq lm ]; } ''
          set -euo pipefail
          plugin=${app}/lib/phi_monero_wallet_ui_backend_plugin.${ext}
          methods=$(lm methods "$plugin" --json | jq -c '[.[].name]')
          test "$methods" = '["view_endpoint","deliver"]' \
            || { echo "FAIL: the backend module's methods are $methods"; exit 1; }
          if grep -aq "has no QString deliver" "$plugin"; then
            echo "FAIL: MoneroWalletUiBackend has no deliver(), so every delivery is refused"; exit 1
          fi
          echo "PASS: the backend module hands deliveries to MoneroWalletUiBackend::deliver()"
          meta=${app}/lib/phi_monero_wallet_ui_backend/metadata.json
          jq -e '[.provides[].intent] | contains(["monero.wallet.unlock", "monero.accounts.manage",
                                                  "monero.wallet.send", "monero.wallet.review_send",
                                                  "monero.wallet.receive_address", "monero.wallet.tx_key",
                                                  "monero.wallet.automate"])' "$meta" > /dev/null \
            || { echo "FAIL: the backend's metadata.json does not provide all seven intents"; exit 1; }
          jq -e '[.provides[] | select(.handoff == true) | .intent] | sort == ["monero.accounts.manage", "monero.wallet.send"]' \
            "$meta" > /dev/null \
            || { echo "FAIL: the hand-offs in the backend's metadata.json are not monero.accounts.manage and monero.wallet.send"; exit 1; }
          echo "PASS: the backend's metadata.json provides the seven intents, with the same hand-offs"
          jq -e '[.uses[].intent] | sort == ["monero.node.configure", "tor.manage"]' "$meta" > /dev/null \
            || { echo "FAIL: the backend's metadata.json does not use the two intents it asks for"; exit 1; }
          echo "PASS: the backend's metadata.json uses monero.node.configure and tor.manage"
          bash ${./ci/no-qml-intents.sh} ${./qml}
          # A view grep can't read is not a clean one.
          unread=$(mktemp -d)
          cp -r ${./qml}/. "$unread"
          ln -s /nonexistent "$unread/Gone.qml"
          if bash ${./ci/no-qml-intents.sh} "$unread" > /dev/null 2>&1; then
            echo "FAIL: ci/no-qml-intents.sh passes a view it can't read"; exit 1
          fi
          echo "PASS: ci/no-qml-intents.sh fails on a view it can't read"
          touch $out
        '';

      # The asks' bookkeeping (src/ask_book.*), without Qt or Basecamp.
      askBook = system:
        let pkgs = logos-module-builder.inputs.nixpkgs.legacyPackages.${system};
        in pkgs.runCommandCC "monero-wallet-ui-ask-book" { } ''
          $CXX -std=c++17 -Wall -Wextra -Werror -I${./src} ${./tests/ask_book_test.cpp} ${./src/ask_book.cpp} -o ask-book
          ./ask-book
          touch $out
        '';

      # monero.wallet.unlock's bookkeeping (src/unlock_book.*), without Qt or Basecamp.
      unlockBook = system:
        let pkgs = logos-module-builder.inputs.nixpkgs.legacyPackages.${system};
        in pkgs.runCommandCC "monero-wallet-ui-unlock-book" { } ''
          $CXX -std=c++17 -Wall -Wextra -Werror -I${./src} ${./tests/unlock_book_test.cpp} ${./src/unlock_book.cpp} -o unlock-book
          ./unlock-book
          touch $out
        '';
    in
    module // {
      packages = builtins.mapAttrs (system: packages:
        if system == "x86_64-windows" then packages
        else packages // {
          intent-probe = probe.packages.${system}.install;
          intent-provider = provider.packages.${system}.install;
          ui-dev = (runners system).ui-dev;
          ui-dev-portable = (runners system).ui-dev-portable;
        }) module.packages;
      apps = builtins.mapAttrs (system: apps:
        if system == "x86_64-windows" || !(apps ? ui-tests) then apps
        else apps // {
          default = apps.default // { program = "${(runners system).default}"; };
          ui-tests = { type = "app"; program = "${(runners system).ui-tests}"; };
        })
        module.apps;
      checks = builtins.mapAttrs (system: checks:
        if system == "x86_64-windows" then checks
        else checks // {
          intent-provider = intentProvider system;
          unlock-book = unlockBook system;
          ask-book = askBook system;
          runners = runnersCheck system;
          backend = backendTest system;
        })
        module.checks;
    };
}
