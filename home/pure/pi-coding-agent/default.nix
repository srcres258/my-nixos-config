{ pkgs
, lib
, config
, inputs
, ...
}:
let
  system = pkgs.stdenv.hostPlatform.system;

  # Declarative Pi extensions.
  #
  # Pi auto-discovers `~/.pi/agent/extensions/*.ts|*.js` and
  # `~/.pi/agent/extensions/<dir>/index.ts`, and it follows symlinks (see
  # collectAutoExtensionEntries in packages/coding-agent/src/core/package-manager.ts).
  # Each entry below is therefore linked from the Nix store into the user
  # extension directory. That keeps extension code immutable while leaving
  # `~/.pi/agent/settings.json` writable, which Pi needs since it writes that
  # file itself (`lastChangelogVersion`, `pi install` adding to `packages`, ...).
  # The few keys Nix does own there are merged in by the activation step below.
  #
  # Key   = name inside ~/.pi/agent/extensions/. Use `foo` for a directory
  #         (needs index.ts or package.json with `pi.extensions`) and
  #         `foo.ts` for a single file.
  # Value = a store path or Nix path. Typical sources:
  #         - pkgs.nur.repos.<user>.<package> for a NUR repository's package.
  #         - inputs.<flake>.packages.${system}.default
  #           for a package directory that ships extensions/, package.json and
  #           its own node_modules/.
  #         - inputs.<flake> + "/extensions/foo.ts" for a bare source file.
  #
  # Caveats:
  #   - Store paths are read-only, so an extension must keep mutable config
  #     and runtime state outside its own directory.
  #   - A flake *source* tree has no node_modules/. Extensions importing npm
  #     dependencies need that flake's package output (or a local derivation)
  #     instead of the raw source path.
  #   - Pi only reads `pi.extensions` from a package directory reached through
  #     this directory. Its `pi.skills` / `pi.prompts` / `pi.themes` entries are
  #     only honoured for packages declared in `settings.json`, so link those
  #     resources separately below.
  #
  # Anything beyond a plain source (custom `target`, `recursive`, ...) is
  # better written as a regular `home.file` entry further down.
  piExtensions = {
    pi-furry-partner = pkgs.nur.repos.srcres258.pi-furry-partner-hd;
    pi-gpt-conv-decode =
      inputs.pi-gpt-conv-decode.packages.${system}.default;
    "pi-gpg-signing.ts" = ./pi-gpg-signing.ts;
    "suggestion-commands.ts" = ./suggestion-commands.ts;
  };

  mkExtensionLink = name: source:
    lib.nameValuePair ".pi/agent/extensions/${name}" { inherit source; };

  # Declarative Pi settings baseline.
  #
  # `~/.pi/agent/settings.json` must stay writable: Pi rewrites it itself
  # (`lastChangelogVersion`, `pi install` appending to `packages`, and
  # `setDefaultModelAndProvider` when a model switch is persisted), and a
  # read-only store symlink would make those writes fail. So the keys below are
  # merged into the existing file at activation time instead of being linked:
  # baseline keys win, every other key Pi wrote is preserved.
  #
  # Consequence: persisting a different model inside Pi only lasts until the
  # next `home-manager switch`, which restores the model set here.
  piSettings = {
    defaultProvider = "deepseek";
    defaultModel = "deepseek-flash";

    # Pin Pi extension packages from npm. Using Pi's native package installer
    # keeps dependencies and updates npm-managed.
    packages = [
      "npm:pi-chatgpt-limit@0.3.1"
      "npm:@ramarivera/pi-prompt-maestro@0.0.1"
      "npm:pi-ask-user@0.18.0"
      "npm:@adeildo/pi-diagrams@7.3.3"
    ];

    # pi-diagrams renders Mermaid blocks itself; Pi's built-in mermaid
    # transformer would otherwise consume them first.
    markdown.mermaid = "off";
  };
  piSettingsBaseline = pkgs.writeText "pi-settings-baseline.json"
    (builtins.toJSON piSettings);
  piSettingsPath = "${config.home.homeDirectory}/.pi/agent/settings.json";

  # The local suggestion extension reads this writable config on each turn.
  # Seed it only once: edits to maxSuggestions must survive future switches.
  suggestionConfig = pkgs.writeText "suggestion-commands-config.json" (builtins.toJSON {
    enabled = true;
    model = "default";
    maxChars = 50;
    maxTokens = 1024;
    maxSuggestions = 3;
  });
  suggestionConfigPath =
    "${config.home.homeDirectory}/.pi/agent/extensions/suggestion-commands.json";

  # The local extension never takes over the editor, so Umi can keep its
  # original editor layout. Preserve every other furry-partner preference.
  furryPartnerConfigBaseline = pkgs.writeText "pi-furry-partner-config-baseline.json"
    (builtins.toJSON { layout = "editor"; });
  furryPartnerConfigPath =
    "${config.xdg.configHome}/pi-furry-partner/config.json";
in
{
  home.packages = [ inputs.pi.packages.${pkgs.system}.default ];

  home.file = lib.mapAttrs' mkExtensionLink piExtensions // {
    # Theme shipped by the pi-furry-partner package above. Resources under
    # `pi.themes` are dropped when the package is loaded as an extension.
    ".pi/agent/themes/pi-furry-night.json".source =
      "${piExtensions.pi-furry-partner}/themes/pi-furry-night.json";
  };

  # ── Activation: merge the Nix baselines into Pi-written settings files ──
  home.activation.initPiSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    mergeJsonBaseline() {
      NAME="$1"
      TARGET="$2"
      BASELINE="$3"

      mkdir -p "$(dirname "$TARGET")"
      if [ ! -f "$TARGET" ]; then
        # First run: seed the file from the baseline alone.
        install -m 0644 "$BASELINE" "$TARGET"
      else
        # Subsequent runs: recursive merge, baseline keys override.
        TMP="$(mktemp "$TARGET.XXXXXX")"
        if ${pkgs.jq}/bin/jq -s '.[0] * .[1]' "$TARGET" "$BASELINE" > "$TMP"; then
          chmod 644 "$TMP"
          # Only replace on a real change, so the mtime stays put otherwise.
          if cmp -s "$TMP" "$TARGET"; then
            rm -f "$TMP"
          else
            mv "$TMP" "$TARGET"
          fi
        else
          rm -f "$TMP"
          echo "$NAME: could not parse $TARGET as JSON, leaving it untouched" >&2
          exit 1
        fi
      fi
    }

    mergeJsonBaseline initPiSettings "${piSettingsPath}" "${piSettingsBaseline}"
    if [ ! -e "${suggestionConfigPath}" ]; then
      install -m 0644 "${suggestionConfig}" "${suggestionConfigPath}"
    fi
    mergeJsonBaseline initFurryPartnerConfig "${furryPartnerConfigPath}" "${furryPartnerConfigBaseline}"
  '';
}
