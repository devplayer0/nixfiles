{ lib, pkgs, inputs, config, ... }:
let
  inherit (builtins) readFile;
  inherit (lib) mkIf mkDefault optional optionalAttrs mapAttrs attrValues types;
  inherit (lib.my) mkOpt' mkBoolOpt';

  cfg = config.my.agents;
  agentPkgs = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system};
  slopGuide = "${pkgs.slop}/share/slop-broker/slop-tools.md";

  # Claude takes individual rule files. Codex and Antigravity share one `AGENTS.md`.
  rules = optionalAttrs cfg.slop.enable { slop = slopGuide; }
    // mapAttrs (name: text: pkgs.writeText "${name}.md" text) cfg.rules;
  agentContext = pkgs.concatText "AGENTS.md" (attrValues rules);
in
{
  options.my.agents = {
    enable = mkBoolOpt' false "Whether to install and configure coding agents (Claude Code, Codex, and Antigravity with `antigravity.enable`).";
    antigravity.enable = mkBoolOpt' false "Whether to also install and configure Antigravity CLI.";
    slop.enable = mkBoolOpt' false "Whether agents use the `slop` client for privileged operations.";
    rules = mkOpt' (types.attrsOf types.lines) { }
      "Named instructions for every agent, installed as individual Claude rules and combined into an `AGENTS.md` for Codex and Antigravity.";
  };

  config = mkIf cfg.enable {
    my.agents.rules.general = mkDefault (readFile ./rules/general.md);

    # `programs.slop.request` installs its own build of `slop`
    home.packages = optional (cfg.slop.enable && !config.programs.slop.request.enable) pkgs.slop;
    home.file = mkIf (cfg.antigravity.enable && rules != { }) {
      ".gemini/AGENTS.md".source = agentContext;
    };

    programs = {
      codex = {
        enable = true;
        package = agentPkgs.codex;
        mutableSettings = true;
        settings.approvals_reviewer = "auto_review";
        settings.sandbox_workspace_write.network_access = true;
        settings.tui = {
          status_line = [
            "model-with-reasoning"
            "current-dir"
            "five-hour-limit"
            "weekly-limit"
            "context-used"
            "context-window-size"
            "total-input-tokens"
            "total-output-tokens"
            "used-tokens"
          ];
          status_line_use_colors = true;
        };
      } // optionalAttrs (rules != { }) {
        context = "${agentContext}";
      };

      claude-code = {
        enable = true;
        package = agentPkgs.claude-code;
        inherit rules;
        settings = {
          model = "opus";
          autoCompactWindow = 350000;
          theme = "auto";
          statusLine = {
            type = "command";
            command = ./claude-statusline.sh;
            padding = 0;
          };
        };
      };
    } // optionalAttrs cfg.antigravity.enable {
      antigravity-cli = {
        enable = true;
        package = agentPkgs.antigravity-cli;
      };
    };
  };
}
