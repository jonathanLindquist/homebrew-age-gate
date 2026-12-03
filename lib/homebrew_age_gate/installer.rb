# frozen_string_literal: true

require "fileutils"

module HomebrewAgeGate
  # Sets up a user config from the committed example. It never overwrites an
  # existing config and never runs Homebrew.
  class Installer
    EXAMPLE_NAME = "config.example.json"

    def initialize(env: ENV, project_root: HomebrewEnv.default_project_root, out: $stdout)
      @env = env
      @project_root = project_root
      @out = out
    end

    def run
      path = Config.path_for(@env)
      raise ConfigError, "cannot find a config location; set HOME or HOMEBREW_AGE_GATE_CONFIG" unless path

      if File.exist?(path)
        @out.puts "Config already exists; left unchanged: #{path}"
      else
        FileUtils.mkdir_p(File.dirname(path))
        FileUtils.cp(File.join(@project_root, EXAMPLE_NAME), path)
        @out.puts "Created config: #{path}"
      end
      Config.load(@env, @project_root)

      @out.puts "Put the wrapper before Homebrew on PATH, for example in ~/.zshrc:"
      @out.puts %(  export PATH="#{File.join(@project_root, "bin")}:$PATH")
      0
    end
  end
end
