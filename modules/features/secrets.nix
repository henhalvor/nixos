# Secrets — declarative secret profiles via sops-nix.
{
  self,
  inputs,
  ...
}: {
  flake.nixosModules.secrets = {
    config,
    lib,
    ...
  }: let
    sharedInteractiveFile = ../../secrets/shared-interactive.yaml;
    authFile = ../../secrets/auth.yaml;
    interactiveKeys = [
      "ANTHROPIC_API_KEY"
      "GEMINI_API_KEY"
      "OPENAI_API_KEY"
      "VERTEXAI_PROJECT"
      "VERTEXAI_LOCATION"
      "COPILOT_GITHUB_TOKEN"
      "OLLAMA_API_KEY"
      "DEEPSEEK_API_KEY"
    ];
  in {
    imports = [inputs.sops-nix.nixosModules.sops];

    sops = {
      age.sshKeyPaths = ["/etc/ssh/ssh_host_ed25519_key"];

      secrets =
        lib.genAttrs interactiveKeys (_: {
          sopsFile = sharedInteractiveFile;
          owner = "henhal";
          mode = "0400";
        })
        // {
          HENHAL_PASSWORD_HASH = {
            sopsFile = authFile;
            neededForUsers = true;
            mode = "0400";
          };
        };

      templates = {
          interactive-ai-env = {
            owner = "henhal";
            mode = "0400";
            content = ''
              ANTHROPIC_API_KEY=${config.sops.placeholder.ANTHROPIC_API_KEY}
              GEMINI_API_KEY=${config.sops.placeholder.GEMINI_API_KEY}
              OPENAI_API_KEY=${config.sops.placeholder.OPENAI_API_KEY}
              VERTEXAI_PROJECT=${config.sops.placeholder.VERTEXAI_PROJECT}
              VERTEXAI_LOCATION=${config.sops.placeholder.VERTEXAI_LOCATION}
              COPILOT_GITHUB_TOKEN=${config.sops.placeholder.COPILOT_GITHUB_TOKEN}
              OLLAMA_API_KEY=${config.sops.placeholder.OLLAMA_API_KEY}
              DEEPSEEK_API_KEY=${config.sops.placeholder.DEEPSEEK_API_KEY}
            '';
          };
      };
    };

    # Inject only the allowlisted interactive loader.
    home-manager.sharedModules = [self.homeModules.secrets];
  };

  flake.homeModules.secrets = {osConfig, ...}: let
    interactiveEnv = osConfig.sops.templates.interactive-ai-env.path;
  in {
    home.file.".local/secrets/load-secrets.sh" = {
      executable = true;
      text = ''
        #!/usr/bin/env bash
        # Only explicitly interactive credentials enter the shell environment.
        unset ANTHROPIC_API_KEY GEMINI_API_KEY OPENAI_API_KEY
        unset VERTEXAI_PROJECT VERTEXAI_LOCATION COPILOT_GITHUB_TOKEN
        unset OLLAMA_API_KEY DEEPSEEK_API_KEY
        set -a
        source ${interactiveEnv}
        set +a
      '';
    };
  };
}
