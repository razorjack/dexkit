# frozen_string_literal: true

require "tmpdir"
require "open3"

module RecipePostgres
  def self.connection_config
    return ENV.fetch("DEX_RECIPE_POSTGRES_URL") if ENV.key?("DEX_RECIPE_POSTGRES_URL")

    # Use a private Unix socket so parallel runs need neither ports nor a shared cluster.
    root = Dir.mktmpdir("dexkit-pg", "/tmp")
    data = File.join(root, "data")
    log = File.join(root, "postgres.log")
    started = false
    at_exit do
      system("pg_ctl", "-D", data, "-s", "stop", "-m", "fast", exception: true) if started
      FileUtils.remove_entry(root)
    end
    output, status = Open3.capture2("initdb", "-D", data, "-A", "trust", "-E", "UTF8", "--no-locale", "-N")
    raise output unless status.success?
    system("pg_ctl", "-D", data, "-s", "-l", log, "-o", "-h '' -k #{root}", "start", exception: true)
    started = true
    { adapter: "postgresql", host: root, database: "postgres" }
  end
end
