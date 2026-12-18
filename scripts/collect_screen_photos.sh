#!/usr/bin/env bash
# Puts the pictures from the three photo runs where the release check full_visual_review reads them.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../outputs/visual-audit"
ruby -ryaml -rfileutils -e '
  folders = { "iphone-small" => "ios-tour/SaneSales-Small-iPhone", "iphone-large" => "ios-tour/iPhone-17-Pro-Max",
              "ipad-13" => "ios-tour/iPad-Pro-13-inch-(M5)", "watch" => "watch-sync",
              "mac-default" => "mac-tour", "mac-minimum" => "mac-tour" }
  names = { "watch-synced" => "after", "watch-empty" => "before" }
  sizes = { "mac-default" => "-1440x900", "mac-minimum" => "-720x480" }
  missing = []
  YAML.safe_load(File.read("../../Tests/VisualScreens.yml"))["screens"].each do |screen|
    screen["devices"].each do |device|
      name = names.fetch(screen["id"], screen["id"].delete_prefix("mac-")) + sizes.fetch(device, "")
      from = File.join(folders.fetch(device), "#{name}.png")
      next missing << from unless File.file?(from)
      FileUtils.mkdir_p("full/#{device}")
      FileUtils.cp(from, "full/#{device}/#{screen["id"]}.png")
    end
  end
  abort("Missing pictures:\n  #{missing.join("\n  ")}") if missing.any?
  puts "Every listed picture is in outputs/visual-audit/full"
'
