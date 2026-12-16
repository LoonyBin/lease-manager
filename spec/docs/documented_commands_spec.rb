# frozen_string_literal: true

require "spec_helper"

# The docs tell a contributor which commands to run. A command that names a
# script the repository does not have costs that contributor an afternoon, so
# the documentation is checked against the repository itself.
RSpec.describe "documented commands" do # rubocop:disable RSpec/DescribeClass
  let(:root) { File.expand_path("../..", __dir__) }
  let(:documented_files) { ["README.md", "docs/TESTING.md"] }
  let(:bin_script) { %r{(?<![/\w])bin/(?<script>[A-Za-z0-9_-]+)} }
  let(:fresh_checkout_setup) do
    testing = read_doc("docs/TESTING.md")

    testing[/### One-time setup \(fresh checkout\).*?^```bash\n(.*?)^```/m, 1]
  end

  def read_doc(file)
    File.read(File.join(root, file), encoding: "UTF-8")
  end

  # The commands a reader is told to run live in fenced code blocks.
  def documented_commands
    documented_files.flat_map do |file|
      read_doc(file).scan(/^```[a-z]*\n(.*?)^```/m).flatten
    end
  end

  def documented_bin_scripts
    documented_commands.flat_map { |command| command.scan(bin_script).map(&:first) }.uniq
  end

  it "names only scripts that exist in bin/" do
    missing = documented_bin_scripts.reject { |script| File.exist?(File.join(root, "bin", script)) }

    expect(missing).to be_empty, -> { "documented but missing from bin/: #{missing.join(', ')}" }
  end

  it "tells the reader to install the Node packages and build the stylesheet" do
    testing = read_doc("docs/TESTING.md")

    expect(testing).to include("npm install").and include("bin/rails tailwindcss:build")
  end

  it "tells the reader to run the suite with the command that exists" do
    testing = read_doc("docs/TESTING.md")

    expect(testing).to include("bundle exec rspec")
  end

  it "installs the gems before it tells the reader to build the stylesheet" do
    expect(fresh_checkout_setup).to match(%r{bin/setup --skip-server.*bin/rails tailwindcss:build}m)
  end
end
