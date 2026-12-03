# frozen_string_literal: true

require_relative "test_helper"

class WrapperIntegrationTest < Minitest::Test
  def test_upgrade_uses_allowlist_freezes_env_and_never_calls_bare_upgrade
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(dir, "Formula/o/oldpkg.rb" => 10)
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_json(scenario_path, {
        "repos" => { "homebrew/core" => tap_repo },
        "outdated" => {
          "formulae" => [{ "name" => "oldpkg" }],
          "casks" => []
        },
        "formulae" => [
          formula_info("oldpkg", tap: "homebrew/core", path: "Formula/o/oldpkg.rb", head: head)
        ],
        "casks" => [],
        "dry_run_output" => "==> Would upgrade 1 outdated package:\nhomebrew/core/oldpkg 1.0 -> 2.0\n"
      })

      stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      assert status.success?, stderr
      assert_match(/homebrew-age-gate plan/, stdout)
      expected_date = `git -C #{tap_repo.shellescape} log -1 --format=%cs #{head.shellescape} -- Formula/o/oldpkg.rb`.strip
      assert_match(/homebrew\/core\/oldpkg age=\d+d definition_commit_date=#{expected_date} reason=old enough/, stdout)

      calls = read_log(log_path)
      assert_includes calls.map { |entry| entry["args"] }, ["outdated", "--json=v2", "--formula"]
      assert_includes calls.map { |entry| entry["args"] }, ["upgrade", "--formula", "--dry-run", "homebrew/core/oldpkg"]
      assert_includes calls.map { |entry| entry["args"] }, ["upgrade", "--formula", "homebrew/core/oldpkg"]
      refute_includes calls.map { |entry| entry["args"] }, ["upgrade"]

      final_call = calls.find { |entry| entry["args"] == ["upgrade", "--formula", "homebrew/core/oldpkg"] }
      assert_equal "1", final_call.fetch("env").fetch("HOMEBREW_NO_AUTO_UPDATE")
      assert_equal "1", final_call.fetch("env").fetch("HOMEBREW_NO_INSTALL_CLEANUP")
      assert_equal "1", final_call.fetch("env").fetch("HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK")
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_explicit_upgrade_accepts_outdated_json_with_nonzero_status
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(dir, "Formula/s/sqlite.rb" => 14)
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_json(scenario_path, {
        "repos" => { "homebrew/core" => tap_repo },
        "outdated" => {
          "formulae" => [{ "name" => "sqlite" }],
          "casks" => []
        },
        "outdated_status" => 1,
        "formulae" => [
          formula_info("sqlite", tap: "homebrew/core", path: "Formula/s/sqlite.rb", head: head, version: "3.53.2")
        ],
        "casks" => [],
        "dry_run_output" => "==> Would upgrade 1 outdated package:\nhomebrew/core/sqlite 3.53.0 -> 3.53.2\n"
      })

      stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade", "sqlite"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      assert status.success?, stderr
      assert_match(/homebrew\/core\/sqlite/, stdout)
      calls = read_log(log_path).map { |entry| entry["args"] }
      assert_includes calls, ["outdated", "--json=v2", "sqlite"]
      assert_includes calls, ["upgrade", "--formula", "--dry-run", "homebrew/core/sqlite"]
      assert_includes calls, ["upgrade", "--formula", "homebrew/core/sqlite"]
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_upgrade_plan_output_separates_and_styles_allowed_and_skipped_groups
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(
        dir,
        "Formula/o/oldpkg.rb" => 10,
        "Formula/y/youngpkg.rb" => 1
      )
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_scenario(
        scenario_path,
        repos: { "homebrew/core" => tap_repo },
        outdated: {
          "formulae" => [{ "name" => "oldpkg" }, { "name" => "youngpkg" }],
          "casks" => []
        },
        formulae: [
          formula_info("oldpkg", tap: "homebrew/core", path: "Formula/o/oldpkg.rb", head: head),
          formula_info("youngpkg", tap: "homebrew/core", path: "Formula/y/youngpkg.rb", head: head)
        ],
        dry_run_output: "==> Would upgrade 1 outdated package:\nhomebrew/core/oldpkg 1.0 -> 2.0\n"
      )

      stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade"],
        env: fake_env(
          dir,
          fake_brew,
          scenario_path,
          log_path,
          "HOMEBREW_AGE_GATE_COLOR" => "always"
        )
      )

      assert status.success?, stderr
      green = Regexp.escape(HomebrewAgeGate::Report::PASTEL_GREEN)
      red = Regexp.escape(HomebrewAgeGate::Report::PASTEL_RED)
      reset = Regexp.escape(HomebrewAgeGate::Report::RESET)
      assert_match(
        %r{\Ahomebrew-age-gate plan\n\n\e\[1;97mAllowed:\e\[0m\n  #{green}homebrew/core/oldpkg#{reset} .*\n\n\e\[1;97mSkipped:\e\[0m\n  #{red}homebrew/core/youngpkg#{reset} }m,
        stdout
      )
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_preflight_defers_root_with_young_dependency_and_exits_zero_without_final_upgrade
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(
        dir,
        "Formula/o/oldpkg.rb" => 10,
        "Formula/y/youngdep.rb" => 1
      )
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_json(scenario_path, {
        "repos" => { "homebrew/core" => tap_repo },
        "outdated" => {
          "formulae" => [{ "name" => "oldpkg" }],
          "casks" => []
        },
        "formulae" => [
          formula_info("oldpkg", tap: "homebrew/core", path: "Formula/o/oldpkg.rb", head: head),
          formula_info("youngdep", tap: "homebrew/core", path: "Formula/y/youngdep.rb", head: head)
        ],
        "casks" => [],
        "dry_run_output" => "==> Would upgrade 2 outdated packages:\nhomebrew/core/oldpkg 1.0 -> 2.0\nhomebrew/core/youngdep 1.0 -> 2.0\n"
      })

      stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      assert status.success?, stderr
      assert_match(/Deferred by dependency preflight:/, stdout)
      assert_match(%r{homebrew/core/oldpkg blocked because dry-run includes blocked packages: homebrew/core/youngdep \(too new\)}, stdout)
      assert_match(/no safely upgradeable packages after dependency preflight/, stdout)
      calls = read_log(log_path).map { |entry| entry["args"] }
      assert_includes calls, ["upgrade", "--formula", "--dry-run", "homebrew/core/oldpkg"]
      refute_includes calls, ["upgrade", "--formula", "homebrew/core/oldpkg"]
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_preflight_reports_each_deferred_root_and_colors_deferred_names
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(
        dir,
        "Formula/l/left-root.rb" => 10,
        "Formula/r/right-root.rb" => 10,
        "Formula/l/left-youngdep.rb" => 1,
        "Formula/r/right-youngdep.rb" => 1
      )
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_scenario(
        scenario_path,
        repos: { "homebrew/core" => tap_repo },
        outdated: {
          "formulae" => [{ "name" => "left-root" }, { "name" => "right-root" }],
          "casks" => []
        },
        formulae: [
          formula_info("left-root", tap: "homebrew/core", path: "Formula/l/left-root.rb", head: head),
          formula_info("right-root", tap: "homebrew/core", path: "Formula/r/right-root.rb", head: head),
          formula_info("left-youngdep", tap: "homebrew/core", path: "Formula/l/left-youngdep.rb", head: head),
          formula_info("right-youngdep", tap: "homebrew/core", path: "Formula/r/right-youngdep.rb", head: head)
        ],
        dry_run_outputs: {
          "upgrade --formula --dry-run homebrew/core/left-root homebrew/core/right-root" => "==> Would upgrade 4 outdated packages:\nhomebrew/core/left-root 1.0 -> 2.0\nhomebrew/core/right-root 1.0 -> 2.0\nhomebrew/core/left-youngdep 1.0 -> 2.0\nhomebrew/core/right-youngdep 1.0 -> 2.0\n",
          "upgrade --formula --dry-run homebrew/core/left-root" => "==> Would upgrade 2 outdated packages:\nhomebrew/core/left-root 1.0 -> 2.0\nhomebrew/core/left-youngdep 1.0 -> 2.0\n",
          "upgrade --formula --dry-run homebrew/core/right-root" => "==> Would upgrade 2 outdated packages:\nhomebrew/core/right-root 1.0 -> 2.0\nhomebrew/core/right-youngdep 1.0 -> 2.0\n"
        }
      )

      stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade"],
        env: fake_env(
          dir,
          fake_brew,
          scenario_path,
          log_path,
          "HOMEBREW_AGE_GATE_COLOR" => "always"
        )
      )

      assert status.success?, stderr
      green = HomebrewAgeGate::Report::PASTEL_GREEN
      red = HomebrewAgeGate::Report::PASTEL_RED
      reset = HomebrewAgeGate::Report::RESET
      assert_equal 2, stdout.scan(/blocked because dry-run includes blocked packages/).length
      assert_includes stdout, "#{green}homebrew/core/left-root#{reset} blocked because dry-run includes blocked packages: #{red}homebrew/core/left-youngdep#{reset} (too new)"
      assert_includes stdout, "#{green}homebrew/core/right-root#{reset} blocked because dry-run includes blocked packages: #{red}homebrew/core/right-youngdep#{reset} (too new)"
      assert_includes stdout, "#{red}homebrew/core/left-youngdep#{reset} #{HomebrewAgeGate::Report::BOLD_WHITE}age#{reset}="
      assert_includes stdout, "#{red}homebrew/core/right-youngdep#{reset} #{HomebrewAgeGate::Report::BOLD_WHITE}age#{reset}="
      assert_match(/no safely upgradeable packages after dependency preflight/, stdout)
      calls = read_log(log_path).map { |entry| entry["args"] }
      assert_includes calls, ["upgrade", "--formula", "--dry-run", "homebrew/core/left-root"]
      assert_includes calls, ["upgrade", "--formula", "--dry-run", "homebrew/core/right-root"]
      refute calls.any? { |args| args.first == "upgrade" && !args.include?("--dry-run") }
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_preflight_salvages_green_formulae_not_blocked_by_young_dependencies
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(
        dir,
        "Formula/s/safe-root.rb" => 10,
        "Formula/b/blocked-root.rb" => 10,
        "Formula/y/youngdep.rb" => 1
      )
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_scenario(
        scenario_path,
        repos: { "homebrew/core" => tap_repo },
        outdated: {
          "formulae" => [{ "name" => "safe-root" }, { "name" => "blocked-root" }],
          "casks" => []
        },
        formulae: [
          formula_info("safe-root", tap: "homebrew/core", path: "Formula/s/safe-root.rb", head: head),
          formula_info("blocked-root", tap: "homebrew/core", path: "Formula/b/blocked-root.rb", head: head),
          formula_info("youngdep", tap: "homebrew/core", path: "Formula/y/youngdep.rb", head: head)
        ],
        dry_run_outputs: {
          "upgrade --formula --dry-run homebrew/core/safe-root homebrew/core/blocked-root" => "==> Would upgrade 3 outdated packages:\nhomebrew/core/safe-root 1.0 -> 2.0\nhomebrew/core/blocked-root 1.0 -> 2.0\nhomebrew/core/youngdep 1.0 -> 2.0\n",
          "upgrade --formula --dry-run homebrew/core/safe-root" => "==> Would upgrade 1 outdated package:\nhomebrew/core/safe-root 1.0 -> 2.0\n",
          "upgrade --formula --dry-run homebrew/core/blocked-root" => "==> Would upgrade 2 outdated packages:\nhomebrew/core/blocked-root 1.0 -> 2.0\nhomebrew/core/youngdep 1.0 -> 2.0\n"
        }
      )

      stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      assert status.success?, stderr
      assert_match(%r{homebrew/core/blocked-root blocked because dry-run includes blocked packages: homebrew/core/youngdep \(too new\)}, stdout)
      calls = read_log(log_path).map { |entry| entry["args"] }
      assert_includes calls, ["upgrade", "--formula", "--dry-run", "homebrew/core/safe-root", "homebrew/core/blocked-root"]
      assert_includes calls, ["upgrade", "--formula", "--dry-run", "homebrew/core/safe-root"]
      assert_includes calls, ["upgrade", "--formula", "--dry-run", "homebrew/core/blocked-root"]
      assert_includes calls, ["upgrade", "--formula", "homebrew/core/safe-root"]
      refute_includes calls, ["upgrade", "--formula", "homebrew/core/blocked-root"]
      refute calls.any? { |args| args.first == "upgrade" && !args.include?("--dry-run") && args.include?("homebrew/core/youngdep") }
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_preflight_unknown_dependency_age_still_fails_closed
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(dir, "Formula/o/oldpkg.rb" => 10)
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_scenario(
        scenario_path,
        repos: { "homebrew/core" => tap_repo },
        outdated: {
          "formulae" => [{ "name" => "oldpkg" }],
          "casks" => []
        },
        formulae: [
          formula_info("oldpkg", tap: "homebrew/core", path: "Formula/o/oldpkg.rb", head: head),
          formula_info("missingdep", tap: "homebrew/core", path: "Formula/m/missingdep.rb", head: head)
        ],
        dry_run_output: "==> Would upgrade 2 outdated packages:\nhomebrew/core/oldpkg 1.0 -> 2.0\nhomebrew/core/missingdep 1.0 -> 2.0\n"
      )

      _stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      refute status.success?
      assert_match(/refusing to upgrade/, stderr)
      assert_match(/homebrew\/core\/missingdep age=unknown/, stderr)
      calls = read_log(log_path).map { |entry| entry["args"] }
      assert_includes calls, ["upgrade", "--formula", "--dry-run", "homebrew/core/oldpkg"]
      refute_includes calls, ["upgrade", "--formula", "homebrew/core/oldpkg"]
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_blank_upgrade_updates_green_formulae_but_ignores_casks
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(
        dir,
        "Formula/o/oldpkg.rb" => 10,
        "Formula/y/youngpkg.rb" => 1,
        "Casks/o/oldapp.rb" => 10,
        "Casks/y/youngapp.rb" => 1
      )
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_scenario(
        scenario_path,
        repos: { "homebrew/core" => tap_repo, "homebrew/cask" => tap_repo },
        outdated: {
          "formulae" => [{ "name" => "oldpkg" }, { "name" => "youngpkg" }],
          "casks" => [{ "name" => "oldapp" }, { "name" => "youngapp" }]
        },
        formulae: [
          formula_info("oldpkg", tap: "homebrew/core", path: "Formula/o/oldpkg.rb", head: head),
          formula_info("youngpkg", tap: "homebrew/core", path: "Formula/y/youngpkg.rb", head: head)
        ],
        casks: [
          cask_info("oldapp", tap: "homebrew/cask", path: "Casks/o/oldapp.rb", head: head),
          cask_info("youngapp", tap: "homebrew/cask", path: "Casks/y/youngapp.rb", head: head)
        ],
        dry_run_outputs: {
          "upgrade --formula --dry-run homebrew/core/oldpkg" => "==> Would upgrade 1 outdated package:\nhomebrew/core/oldpkg 1.0 -> 2.0\n",
          "upgrade --cask --dry-run homebrew/cask/oldapp" => "==> Would upgrade 1 outdated package:\nhomebrew/cask/oldapp 1.0 -> 2.0\n"
        }
      )

      stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      assert status.success?, stderr
      assert_match(/homebrew\/core\/oldpkg/, stdout)
      assert_match(/homebrew\/core\/youngpkg/, stdout)
      refute_match(/homebrew\/cask\/oldapp/, stdout)
      refute_match(/homebrew\/cask\/youngapp/, stdout)

      calls = read_log(log_path).map { |entry| entry["args"] }
      assert_includes calls, ["outdated", "--json=v2", "--formula"]
      assert_includes calls, ["upgrade", "--formula", "--dry-run", "homebrew/core/oldpkg"]
      assert_includes calls, ["upgrade", "--formula", "homebrew/core/oldpkg"]

      upgrade_calls = calls.select { |args| args.first == "upgrade" && !args.include?("--dry-run") }
      refute upgrade_calls.any? { |args| args.include?("homebrew/core/youngpkg") }
      refute calls.any? { |args| args.first == "upgrade" && args.include?("--cask") }
      refute calls.any? { |args| args.include?("homebrew/cask/oldapp") }
      refute upgrade_calls.any? { |args| args.include?("homebrew/cask/youngapp") }
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_empty_allowlist_exits_zero_without_upgrade
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(dir, "Formula/y/youngpkg.rb" => 1)
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_json(scenario_path, {
        "repos" => { "homebrew/core" => tap_repo },
        "outdated" => {
          "formulae" => [{ "name" => "youngpkg" }],
          "casks" => []
        },
        "formulae" => [
          formula_info("youngpkg", tap: "homebrew/core", path: "Formula/y/youngpkg.rb", head: head)
        ],
        "casks" => [],
        "dry_run_output" => ""
      })

      stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      assert status.success?, stderr
      assert_match(/no eligible packages/, stdout)
      calls = read_log(log_path).map { |entry| entry["args"] }
      refute calls.any? { |args| args.first == "upgrade" }
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_non_upgrade_execs_real_brew_directly
    Dir.mktmpdir do |dir|
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_json(scenario_path, {
        "repos" => {},
        "outdated" => { "formulae" => [], "casks" => [] },
        "formulae" => [],
        "casks" => [],
        "dry_run_output" => ""
      })

      stdout, stderr, status = run_bin(
        ["bin/brew", "info", "jq"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      assert status.success?, stderr
      assert_match(/"formulae"/, stdout)
      assert_equal [["info", "jq"]], read_log(log_path).map { |entry| entry["args"] }
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_outdated_prints_age_gate_dates_with_color
    Dir.mktmpdir do |dir|
      # `brew outdated` annotation measures age against the real clock, so the
      # fixture commits must be relative to now, not a fixed date.
      tap_repo, head = create_tap_repo(
        dir,
        "Formula/o/oldpkg.rb" => 10,
        "Formula/y/youngpkg.rb" => 1
      )
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_json(scenario_path, {
        "repos" => { "homebrew/core" => tap_repo },
        "outdated" => {
          "formulae" => [{ "name" => "oldpkg" }, { "name" => "youngpkg" }],
          "casks" => []
        },
        "outdated_text" => "oldpkg 1.0 < 2.0\nyoungpkg 1.0 < 2.0\n",
        "formulae" => [
          formula_info("oldpkg", tap: "homebrew/core", path: "Formula/o/oldpkg.rb", head: head),
          formula_info("youngpkg", tap: "homebrew/core", path: "Formula/y/youngpkg.rb", head: head)
        ],
        "casks" => [],
        "dry_run_output" => ""
      })

      stdout, stderr, status = run_bin(
        ["bin/brew", "outdated"],
        env: fake_env(
          dir,
          fake_brew,
          scenario_path,
          log_path,
          "HOMEBREW_AGE_GATE_COLOR" => "always"
        )
      )

      assert status.success?, stderr
      assert_includes stdout, "\e[38;2;255;190;120m\e[4mcurrent version\e[0m"
      assert_includes stdout, "\e[38;2;255;190;120m\e[4mlatest version\e[0m"
      assert_match(/\e\[38;2;119;221;119moldpkg\e\[0m\s+1\.0\s+2\.0\.0\s+\d+d/, stdout)
      assert_match(/\e\[38;2;255;154;162myoungpkg\e\[0m\s+1\.0\s+2\.0\.0\s+\d+d/, stdout)
      refute_includes stdout, "\e[38;2;119;221;119m2.0.0"
      refute_includes stdout, "\e[38;2;255;190;120m2.0.0"
      refute_includes stdout, "|"
      refute_includes stdout, "date:"
      calls = read_log(log_path).map { |entry| entry["args"] }
      assert_includes calls, ["outdated"]
      assert_includes calls, ["info", "--json=v2", "oldpkg", "youngpkg"]
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_outdated_json_passes_through_without_annotations
    Dir.mktmpdir do |dir|
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_scenario(
        scenario_path,
        repos: {},
        outdated: { "formulae" => [{ "name" => "oldpkg" }], "casks" => [] }
      )

      stdout, stderr, status = run_bin(
        ["bin/brew", "outdated", "--json=v2"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      assert status.success?, stderr
      refute_includes stdout, "date:"
      assert_equal({ "formulae" => [{ "name" => "oldpkg" }], "casks" => [] }, JSON.parse(stdout))
      assert_equal [["outdated", "--json=v2"]], read_log(log_path).map { |entry| entry["args"] }
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_outdated_falls_back_to_raw_output_when_annotation_info_lookup_fails
    Dir.mktmpdir do |dir|
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_scenario(
        scenario_path,
        repos: {},
        outdated: { "formulae" => [{ "name" => "oldpkg" }], "casks" => [] },
        outdated_text: "oldpkg 1.0 < 2.0\n",
        info_status: 1,
        info_stderr: "Error: No available formula with the name oldpkg.\n"
      )

      stdout, stderr, status = run_bin(
        ["bin/brew", "outdated"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      assert status.success?, stderr
      assert_equal "oldpkg 1.0 < 2.0\n", stdout
      assert_includes stderr, "homebrew-age-gate: unable to annotate oldpkg"
      assert_includes stderr, "Command failed: brew info --json=v2 oldpkg"
      assert_includes stderr, "Error: No available formula with the name oldpkg."
      assert_equal(
        [["outdated"], ["info", "--json=v2", "oldpkg"], ["info", "--json=v2", "oldpkg"]],
        read_log(log_path).map { |entry| entry["args"] }
      )
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_outdated_continues_annotating_other_packages_when_one_tap_is_untrusted
    Dir.mktmpdir do |dir|
      now = Time.utc(2026, 6, 18, 12, 0, 0)
      tap_repo, head = create_tap_repo_at(dir, now, "Formula/o/oldpkg.rb" => 10)
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      trust_error = "Error: Refusing to load formula steipete/tap/codexbar from untrusted tap steipete/tap.\n" \
        "Run `brew trust --formula steipete/tap/codexbar` or `brew trust steipete/tap` to trust it.\n"
      write_scenario(
        scenario_path,
        repos: { "homebrew/core" => tap_repo },
        outdated: {
          "formulae" => [{ "name" => "oldpkg" }, { "name" => "codexbar" }],
          "casks" => []
        },
        outdated_text: "oldpkg 1.0 < 2.0\ncodexbar 0.36.1 < 0.37.0\n",
        formulae: [
          formula_info("oldpkg", tap: "homebrew/core", path: "Formula/o/oldpkg.rb", head: head)
        ],
        info_failures: {
          "codexbar" => { "status" => 1, "stderr" => trust_error }
        }
      )

      stdout, stderr, status = run_bin(
        ["bin/brew", "outdated"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      assert status.success?, stderr
      assert_includes stdout, "codexbar 0.36.1 < 0.37.0"
      assert_includes stdout, "Formulae\n"
      assert_match(/oldpkg\s+1\.0\s+2\.0\.0\s+\d+d/, stdout)
      assert_includes stderr, "homebrew-age-gate: unable to annotate codexbar"
      assert_includes stderr, "brew trust steipete/tap"
      refute_includes stderr, "Command failed: brew info --json=v2 oldpkg codexbar"
      assert_equal(
        [
          ["outdated"],
          ["info", "--json=v2", "oldpkg", "codexbar"],
          ["info", "--json=v2", "oldpkg"],
          ["info", "--json=v2", "codexbar"],
          ["--repository", "homebrew/core"]
        ],
        read_log(log_path).map { |entry| entry["args"] }
      )
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_outdated_annotates_stdout_when_brew_returns_nonzero
    Dir.mktmpdir do |dir|
      now = Time.utc(2026, 6, 18, 12, 0, 0)
      tap_repo, head = create_tap_repo_at(dir, now, "Formula/o/oldpkg.rb" => 10)
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_json(scenario_path, {
        "repos" => { "homebrew/core" => tap_repo },
        "outdated" => { "formulae" => [{ "name" => "oldpkg" }], "casks" => [] },
        "outdated_text" => "oldpkg 1.0 < 2.0\n",
        "outdated_status" => 1,
        "formulae" => [
          formula_info("oldpkg", tap: "homebrew/core", path: "Formula/o/oldpkg.rb", head: head)
        ],
        "casks" => [],
        "dry_run_output" => ""
      })

      stdout, stderr, status = run_bin(
        ["bin/brew", "outdated", "oldpkg"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      refute status.success?, stderr
      assert_includes stdout, "name    current version  latest version  age\n"
      assert_match(/oldpkg\s+1\.0\s+2\.0\.0\s+\d+d/, stdout)
      refute_includes stdout, "|"
      refute_includes stdout, "date:"
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_user_dry_run_prints_validated_preflight_and_skips_final_upgrade
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(dir, "Formula/o/oldpkg.rb" => 10)
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_scenario(
        scenario_path,
        repos: { "homebrew/core" => tap_repo },
        outdated: { "formulae" => [{ "name" => "oldpkg" }], "casks" => [] },
        formulae: [
          formula_info("oldpkg", tap: "homebrew/core", path: "Formula/o/oldpkg.rb", head: head)
        ],
        dry_run_output: "==> Would upgrade 1 outdated package:\nhomebrew/core/oldpkg 1.0 -> 2.0\n"
      )

      stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade", "--dry-run"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      assert status.success?, stderr
      assert_match(/Would upgrade/, stdout)
      calls = read_log(log_path).map { |entry| entry["args"] }
      assert_includes calls, ["upgrade", "--formula", "--dry-run", "homebrew/core/oldpkg"]
      refute_includes calls, ["upgrade", "--formula", "homebrew/core/oldpkg"]
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_user_dry_run_reports_deferred_formulae_blocked_by_young_dependencies
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(
        dir,
        "Formula/s/safe-root.rb" => 10,
        "Formula/b/blocked-root.rb" => 10,
        "Formula/y/youngdep.rb" => 1
      )
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_scenario(
        scenario_path,
        repos: { "homebrew/core" => tap_repo },
        outdated: {
          "formulae" => [{ "name" => "safe-root" }, { "name" => "blocked-root" }],
          "casks" => []
        },
        formulae: [
          formula_info("safe-root", tap: "homebrew/core", path: "Formula/s/safe-root.rb", head: head),
          formula_info("blocked-root", tap: "homebrew/core", path: "Formula/b/blocked-root.rb", head: head),
          formula_info("youngdep", tap: "homebrew/core", path: "Formula/y/youngdep.rb", head: head)
        ],
        dry_run_outputs: {
          "upgrade --formula --dry-run homebrew/core/safe-root homebrew/core/blocked-root" => "==> Would upgrade 3 outdated packages:\nhomebrew/core/safe-root 1.0 -> 2.0\nhomebrew/core/blocked-root 1.0 -> 2.0\nhomebrew/core/youngdep 1.0 -> 2.0\n",
          "upgrade --formula --dry-run homebrew/core/safe-root" => "==> Would upgrade 1 outdated package:\nhomebrew/core/safe-root 1.0 -> 2.0\n",
          "upgrade --formula --dry-run homebrew/core/blocked-root" => "==> Would upgrade 2 outdated packages:\nhomebrew/core/blocked-root 1.0 -> 2.0\nhomebrew/core/youngdep 1.0 -> 2.0\n"
        }
      )

      stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade", "--dry-run"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      assert status.success?, stderr
      assert_match(/Would upgrade 1 outdated package:/, stdout)
      assert_match(%r{homebrew/core/safe-root 1\.0 -> 2\.0}, stdout)
      assert_match(%r{homebrew/core/blocked-root blocked because dry-run includes blocked packages: homebrew/core/youngdep \(too new\)}, stdout)
      calls = read_log(log_path).map { |entry| entry["args"] }
      assert_includes calls, ["upgrade", "--formula", "--dry-run", "homebrew/core/safe-root"]
      refute_includes calls, ["upgrade", "--formula", "homebrew/core/safe-root"]
      refute calls.any? { |args| args.first == "upgrade" && !args.include?("--dry-run") }
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_preflight_falls_back_to_single_root_final_upgrades_when_recombined_batch_is_blocked
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(
        dir,
        "Formula/l/left-root.rb" => 10,
        "Formula/r/right-root.rb" => 10,
        "Formula/y/youngdep.rb" => 1
      )
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_scenario(
        scenario_path,
        repos: { "homebrew/core" => tap_repo },
        outdated: {
          "formulae" => [{ "name" => "left-root" }, { "name" => "right-root" }],
          "casks" => []
        },
        formulae: [
          formula_info("left-root", tap: "homebrew/core", path: "Formula/l/left-root.rb", head: head),
          formula_info("right-root", tap: "homebrew/core", path: "Formula/r/right-root.rb", head: head),
          formula_info("youngdep", tap: "homebrew/core", path: "Formula/y/youngdep.rb", head: head)
        ],
        dry_run_outputs: {
          "upgrade --formula --dry-run homebrew/core/left-root homebrew/core/right-root" => "==> Would upgrade 3 outdated packages:\nhomebrew/core/left-root 1.0 -> 2.0\nhomebrew/core/right-root 1.0 -> 2.0\nhomebrew/core/youngdep 1.0 -> 2.0\n",
          "upgrade --formula --dry-run homebrew/core/left-root" => "==> Would upgrade 1 outdated package:\nhomebrew/core/left-root 1.0 -> 2.0\n",
          "upgrade --formula --dry-run homebrew/core/right-root" => "==> Would upgrade 1 outdated package:\nhomebrew/core/right-root 1.0 -> 2.0\n"
        }
      )

      _stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      assert status.success?, stderr
      calls = read_log(log_path).map { |entry| entry["args"] }
      assert_includes calls, ["upgrade", "--formula", "--dry-run", "homebrew/core/left-root", "homebrew/core/right-root"]
      assert_includes calls, ["upgrade", "--formula", "--dry-run", "homebrew/core/left-root"]
      assert_includes calls, ["upgrade", "--formula", "--dry-run", "homebrew/core/right-root"]
      assert_includes calls, ["upgrade", "--formula", "homebrew/core/left-root"]
      assert_includes calls, ["upgrade", "--formula", "homebrew/core/right-root"]
      refute calls.any? { |args| args.first == "upgrade" && !args.include?("--dry-run") && args.include?("homebrew/core/youngdep") }
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_unknown_flag_fails_before_any_brew_command
    Dir.mktmpdir do |dir|
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_scenario(
        scenario_path,
        repos: {},
        outdated: { "formulae" => [], "casks" => [] }
      )

      _stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade", "--future-homebrew-flag", "oldpkg"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      refute status.success?
      assert_match(/Unsupported or unsafe/, stderr)
      assert_empty read_log(log_path)
    end
  end

  def test_preflight_unparseable_output_fails_closed_without_final_upgrade
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(dir, "Formula/o/oldpkg.rb" => 10)
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_scenario(
        scenario_path,
        repos: { "homebrew/core" => tap_repo },
        outdated: { "formulae" => [{ "name" => "oldpkg" }], "casks" => [] },
        formulae: [
          formula_info("oldpkg", tap: "homebrew/core", path: "Formula/o/oldpkg.rb", head: head)
        ],
        dry_run_output: "==> Would upgrade 1 outdated package:\n"
      )

      _stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      refute status.success?
      assert_match(/could not parse any package names/, stderr)
      calls = read_log(log_path).map { |entry| entry["args"] }
      assert_includes calls, ["upgrade", "--formula", "--dry-run", "homebrew/core/oldpkg"]
      refute_includes calls, ["upgrade", "--formula", "homebrew/core/oldpkg"]
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_preflight_brew_failure_is_propagated_without_final_upgrade
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(dir, "Formula/o/oldpkg.rb" => 10)
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_scenario(
        scenario_path,
        repos: { "homebrew/core" => tap_repo },
        outdated: { "formulae" => [{ "name" => "oldpkg" }], "casks" => [] },
        formulae: [
          formula_info("oldpkg", tap: "homebrew/core", path: "Formula/o/oldpkg.rb", head: head)
        ],
        dry_run_output: "preflight failed\n",
        dry_run_status: 42
      )

      stdout, _stderr, status = run_bin(
        ["bin/brew", "upgrade"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      assert_equal 42, status.exitstatus
      assert_match(/preflight failed/, stdout)
      calls = read_log(log_path).map { |entry| entry["args"] }
      assert_includes calls, ["upgrade", "--formula", "--dry-run", "homebrew/core/oldpkg"]
      refute_includes calls, ["upgrade", "--formula", "homebrew/core/oldpkg"]
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_plan_command_never_runs_upgrade
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(dir, "Formula/o/oldpkg.rb" => 10)
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_scenario(
        scenario_path,
        repos: { "homebrew/core" => tap_repo },
        outdated: { "formulae" => [{ "name" => "oldpkg" }], "casks" => [] },
        formulae: [
          formula_info("oldpkg", tap: "homebrew/core", path: "Formula/o/oldpkg.rb", head: head)
        ]
      )

      stdout, stderr, status = run_bin(
        ["bin/homebrew-age-gate", "plan"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      assert status.success?, stderr
      assert_match(/Allowed:/, stdout)
      calls = read_log(log_path).map { |entry| entry["args"] }
      refute calls.any? { |args| args.first == "upgrade" }
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_config_error_aborts_before_any_brew_command
    Dir.mktmpdir do |dir|
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      config_path = File.join(dir, "config.json")
      write_json(config_path, { "min_age_days" => "seven" })
      write_scenario(
        scenario_path,
        repos: {},
        outdated: { "formulae" => [], "casks" => [] }
      )

      _stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade"],
        env: fake_env(
          dir,
          fake_brew,
          scenario_path,
          log_path,
          "HOMEBREW_AGE_GATE_CONFIG" => config_path
        )
      )

      refute status.success?
      assert_match(/min_age_days/, stderr)
      assert_empty read_log(log_path)
    end
  end

  def test_auto_update_cask_allowed_by_config_uses_fake_final_upgrade
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(dir, "Casks/s/slack.rb" => 10)
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      config_path = File.join(dir, "config.json")
      write_json(config_path, {
        "allow_auto_updates_casks" => ["homebrew/cask/slack"]
      })
      write_scenario(
        scenario_path,
        repos: { "homebrew/cask" => tap_repo },
        outdated: { "formulae" => [], "casks" => [{ "name" => "slack" }] },
        casks: [
          cask_info("slack", tap: "homebrew/cask", path: "Casks/s/slack.rb", head: head, auto_updates: true)
        ],
        dry_run_output: "==> Would upgrade 1 outdated package:\nhomebrew/cask/slack 4.0 -> 5.0\n"
      )

      stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade", "--cask"],
        env: fake_env(
          dir,
          fake_brew,
          scenario_path,
          log_path,
          "HOMEBREW_AGE_GATE_CONFIG" => config_path
        )
      )

      assert status.success?, stderr
      assert_match(/homebrew\/cask\/slack/, stdout)
      calls = read_log(log_path).map { |entry| entry["args"] }
      assert_includes calls, ["outdated", "--json=v2", "--cask"]
      assert_includes calls, ["upgrade", "--cask", "--dry-run", "homebrew/cask/slack"]
      assert_includes calls, ["upgrade", "--cask", "homebrew/cask/slack"]
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_doctor_does_not_execute_brew
    Dir.mktmpdir do |dir|
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_scenario(
        scenario_path,
        repos: {},
        outdated: { "formulae" => [], "casks" => [] }
      )

      stdout, stderr, status = run_bin(
        ["bin/homebrew-age-gate", "doctor"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      assert status.success?, stderr
      assert_match(/doctor ok/, stdout)
      assert_match(/config path: .* \(not found; using defaults\)/, stdout)
      assert_empty read_log(log_path)
    end
  end

  def test_install_creates_config_from_example_once_and_never_runs_brew
    Dir.mktmpdir do |dir|
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      env = fake_env(dir, fake_brew, File.join(dir, "scenario.json"), log_path,
        "XDG_CONFIG_HOME" => nil, "HOMEBREW_AGE_GATE_CONFIG" => nil)
      config_path = File.join(dir, ".config", "homebrew-age-gate", "config.json")

      stdout, stderr, status = run_bin(["bin/homebrew-age-gate", "install"], env: env)

      assert status.success?, stderr
      assert_includes stdout, "Created config: #{config_path}"
      assert_includes stdout, %(export PATH="#{File.join(TestHelpers::ROOT, "bin")}:$PATH")
      assert_equal File.read(File.join(TestHelpers::ROOT, "config.example.json")), File.read(config_path)

      write_json(config_path, { "min_age_days" => 3 })
      stdout, stderr, status = run_bin(["bin/homebrew-age-gate", "install"], env: env)

      assert status.success?, stderr
      assert_includes stdout, "left unchanged: #{config_path}"
      assert_equal 3, JSON.parse(File.read(config_path)).fetch("min_age_days")
      assert_empty read_log(log_path)
    end
  end

  def test_install_rejects_an_invalid_existing_config
    Dir.mktmpdir do |dir|
      config_path = File.join(dir, "custom.json")
      write_json(config_path, { "min_age_days" => -1 })
      env = { "HOME" => dir, "PATH" => ENV.fetch("PATH"), "HOMEBREW_AGE_GATE_CONFIG" => config_path }

      _stdout, stderr, status = run_bin(["bin/homebrew-age-gate", "install"], env: env)

      refute status.success?
      assert_match(/min_age_days must be a non-negative integer/, stderr)
    end
  end

  def test_wrapper_points_homebrew_trust_store_away_from_project_local_xdg_config_home
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(dir, "Formula/o/oldpkg.rb" => 10)
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_scenario(
        scenario_path,
        repos: { "homebrew/core" => tap_repo },
        outdated: { "formulae" => [{ "name" => "oldpkg" }], "casks" => [] },
        formulae: [
          formula_info("oldpkg", tap: "homebrew/core", path: "Formula/o/oldpkg.rb", head: head)
        ],
        dry_run_output: "==> Would upgrade 1 outdated package:\nhomebrew/core/oldpkg 1.0 -> 2.0\n"
      )

      _stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade"],
        env: fake_env(
          dir,
          fake_brew,
          scenario_path,
          log_path,
          "XDG_CONFIG_HOME" => TestHelpers::ROOT
        )
      )

      assert status.success?, stderr
      read_log(log_path).each do |entry|
        assert_equal File.join(dir, ".homebrew"), entry.fetch("env").fetch("HOMEBREW_USER_CONFIG_HOME")
      end
    end
  end

  def test_trust_pass_through_and_outdated_metadata_use_same_homebrew_config_home
    Dir.mktmpdir do |dir|
      tap_repo, head = create_tap_repo(dir, "Formula/o/oldpkg.rb" => 10)
      fake_brew = make_fake_brew(dir)
      log_path = File.join(dir, "brew.log")
      scenario_path = File.join(dir, "scenario.json")
      write_scenario(
        scenario_path,
        repos: { "homebrew/core" => tap_repo },
        outdated: { "formulae" => [{ "name" => "oldpkg" }], "casks" => [] },
        outdated_text: "oldpkg 1.0 < 2.0\n",
        formulae: [
          formula_info("oldpkg", tap: "homebrew/core", path: "Formula/o/oldpkg.rb", head: head)
        ]
      )
      env = fake_env(
        dir,
        fake_brew,
        scenario_path,
        log_path,
        "XDG_CONFIG_HOME" => TestHelpers::ROOT
      )

      _trust_stdout, trust_stderr, trust_status = run_bin(["bin/brew", "trust", "steipete/tap"], env: env)
      _outdated_stdout, outdated_stderr, outdated_status = run_bin(["bin/brew", "outdated"], env: env)

      assert trust_status.success?, trust_stderr
      assert outdated_status.success?, outdated_stderr
      config_homes = read_log(log_path).map { |entry| entry.fetch("env").fetch("HOMEBREW_USER_CONFIG_HOME") }.uniq
      assert_equal [File.join(dir, ".homebrew")], config_homes
      assert_equal(
        [["trust", "steipete/tap"], ["outdated"], ["info", "--json=v2", "oldpkg"], ["--repository", "homebrew/core"]],
        read_log(log_path).map { |entry| entry["args"] }
      )
    end
  end

  UNSAFE_PROMPT = "[y/N]"

  def test_unsafe_upgrade_bypasses_named_root_and_its_young_dependency_after_one_confirmation
    Dir.mktmpdir do |dir|
      fake_brew, scenario_path, log_path = unsafe_fixture(
        dir,
        "upgrade --formula --dry-run homebrew/core/gh" =>
          "==> Would upgrade 2 outdated packages:\nhomebrew/core/gh 1.0 -> 2.0\nhomebrew/core/youngdep 1.0 -> 2.0\n"
      )

      stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade", "--unsafe", "gh"],
        env: fake_env(dir, fake_brew, scenario_path, log_path),
        stdin_data: "yes\n"
      )

      assert status.success?, stderr
      assert_match(%r{homebrew/core/gh age=\d+d .* reason=too new; age gate bypassed by --unsafe}, stdout)
      assert_match(%r{Skipped:\n  homebrew/core/uv age=\d+d .* reason=too new\n}, stdout)
      assert_match(%r{Age gate bypassed with --unsafe:\n  homebrew/core/gh .*\n  homebrew/core/youngdep .*bypassed by --unsafe}, stdout)
      assert_equal 1, stderr.scan(UNSAFE_PROMPT).length
      assert_match(/upgrade 2 package\(s\) that are too new/, stderr)

      calls = read_log(log_path).map { |entry| entry["args"] }
      assert_includes calls, ["upgrade", "--formula", "homebrew/core/gh"]
      refute(calls.any? { |args| args.include?("--unsafe") }, "--unsafe reached real Homebrew")
      refute(calls.any? { |args| args.first == "upgrade" && args.include?("homebrew/core/uv") }, "unnamed too-new package was upgraded")
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_unsafe_upgrade_of_several_packages_prompts_once_and_upgrades_one_allowlist
    Dir.mktmpdir do |dir|
      fake_brew, scenario_path, log_path = unsafe_fixture(
        dir,
        "upgrade --formula --dry-run homebrew/core/gh homebrew/core/uv" =>
          "==> Would upgrade 2 outdated packages:\nhomebrew/core/gh 1.0 -> 2.0\nhomebrew/core/uv 1.0 -> 2.0\n"
      )

      _stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade", "--unsafe", "gh", "uv"],
        env: fake_env(dir, fake_brew, scenario_path, log_path),
        stdin_data: "y\n"
      )

      assert status.success?, stderr
      assert_equal 1, stderr.scan(UNSAFE_PROMPT).length
      calls = read_log(log_path).map { |entry| entry["args"] }
      final_calls = calls.select { |args| args.first == "upgrade" && !args.include?("--dry-run") }
      assert_equal [["upgrade", "--formula", "homebrew/core/gh", "homebrew/core/uv"]], final_calls
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_unsafe_upgrade_without_confirmation_submits_no_final_upgrade
    ["", "\n", "no\n"].each do |answer|
      Dir.mktmpdir do |dir|
        fake_brew, scenario_path, log_path = unsafe_fixture(
          dir,
          "upgrade --formula --dry-run homebrew/core/gh" =>
            "==> Would upgrade 1 outdated package:\nhomebrew/core/gh 1.0 -> 2.0\n"
        )

        _stdout, stderr, status = run_bin(
          ["bin/brew", "upgrade", "--unsafe", "gh"],
          env: fake_env(dir, fake_brew, scenario_path, log_path),
          stdin_data: answer
        )

        refute status.success?, "answer #{answer.inspect} should decline"
        assert_match(/unsafe upgrade not confirmed; nothing was upgraded/, stderr)
        calls = read_log(log_path).map { |entry| entry["args"] }
        assert_includes calls, ["upgrade", "--formula", "--dry-run", "homebrew/core/gh"]
        refute_includes calls, ["upgrade", "--formula", "homebrew/core/gh"]
        assert_no_real_brew_calls!(log_path)
      end
    end
  end

  def test_unsafe_upgrade_still_fails_closed_on_unknown_age_dependency
    Dir.mktmpdir do |dir|
      fake_brew, scenario_path, log_path = unsafe_fixture(
        dir,
        "upgrade --formula --dry-run homebrew/core/gh" =>
          "==> Would upgrade 2 outdated packages:\nhomebrew/core/gh 1.0 -> 2.0\nhomebrew/core/missingdep 1.0 -> 2.0\n"
      )

      _stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade", "--unsafe", "gh"],
        env: fake_env(dir, fake_brew, scenario_path, log_path),
        stdin_data: "yes\n"
      )

      refute status.success?
      assert_match(/refusing to upgrade/, stderr)
      assert_match(%r{homebrew/core/missingdep age=unknown}, stderr)
      refute_includes stderr, UNSAFE_PROMPT
      refute_includes read_log(log_path).map { |entry| entry["args"] }, ["upgrade", "--formula", "homebrew/core/gh"]
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_unsafe_dry_run_reports_bypass_without_prompt_or_final_upgrade
    Dir.mktmpdir do |dir|
      fake_brew, scenario_path, log_path = unsafe_fixture(
        dir,
        "upgrade --formula --dry-run homebrew/core/gh" =>
          "==> Would upgrade 1 outdated package:\nhomebrew/core/gh 1.0 -> 2.0\n"
      )

      stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade", "--unsafe", "--dry-run", "gh"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      assert status.success?, stderr
      assert_match(%r{Age gate bypassed with --unsafe:\n  homebrew/core/gh }, stdout)
      assert_match(%r{Would upgrade 1 outdated package}, stdout)
      refute_includes stderr, UNSAFE_PROMPT
      calls = read_log(log_path).map { |entry| entry["args"] }
      refute_includes calls, ["upgrade", "--formula", "homebrew/core/gh"]
      assert_no_real_brew_calls!(log_path)
    end
  end

  def test_unsafe_without_names_fails_before_any_brew_command
    Dir.mktmpdir do |dir|
      fake_brew, scenario_path, log_path = unsafe_fixture(dir, {})

      _stdout, stderr, status = run_bin(
        ["bin/brew", "upgrade", "--unsafe"],
        env: fake_env(dir, fake_brew, scenario_path, log_path)
      )

      refute status.success?
      assert_match(/--unsafe requires explicit package names/, stderr)
      assert_empty read_log(log_path)
    end
  end

  private

  # gh and uv are too new (3d and 2d), youngdep is a too-new dependency, and
  # missingdep has no tap history. The fake `outdated` ignores names, so uv
  # stands in for a too-new package the user did not name.
  def unsafe_fixture(dir, dry_run_outputs)
    tap_repo, head = create_tap_repo(
      dir,
      "Formula/g/gh.rb" => 3,
      "Formula/u/uv.rb" => 2,
      "Formula/y/youngdep.rb" => 1
    )
    fake_brew = make_fake_brew(dir)
    log_path = File.join(dir, "brew.log")
    scenario_path = File.join(dir, "scenario.json")
    write_scenario(
      scenario_path,
      repos: { "homebrew/core" => tap_repo },
      outdated: { "formulae" => [{ "name" => "gh" }, { "name" => "uv" }], "casks" => [] },
      formulae: [
        formula_info("gh", tap: "homebrew/core", path: "Formula/g/gh.rb", head: head),
        formula_info("uv", tap: "homebrew/core", path: "Formula/u/uv.rb", head: head),
        formula_info("youngdep", tap: "homebrew/core", path: "Formula/y/youngdep.rb", head: head),
        formula_info("missingdep", tap: "homebrew/core", path: "Formula/m/missingdep.rb", head: head)
      ],
      dry_run_outputs: dry_run_outputs
    )
    [fake_brew, scenario_path, log_path]
  end
end
