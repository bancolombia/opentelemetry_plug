import Config

config :git_hooks,
  auto_install: System.get_env("SKIP_GIT_HOOKS") != "true",
  verbose: true,
  hooks: [
    pre_commit: [
      tasks: [
        {:cmd,
         "mix format --check-formatted && mix sobelow && mix credo --strict && mix dialyzer && mix test"}
      ]
    ]
  ]
