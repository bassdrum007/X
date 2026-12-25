# frozen_string_literal: true

require "yaml"

TOTAL = "🎯 总模式"
AIRPORTS = "✈️ 机场"
TRAFFIC = "📶 流量"

def check_probe(probe)
  url = probe.fetch("url")
  status = probe.fetch("expected-status", "200")
  unless url.is_a?(String) && url.match?(%r{\Ahttps://[a-z0-9.-]+\.[a-z]{2,}(?:/[a-z0-9./_-]*)?\z}i)
    raise ArgumentError, "invalid Z01 probe URL"
  end
  unless status.is_a?(String) && status.match?(/\A[1-5]\d{2}\z/)
    raise ArgumentError, "invalid Z01 expected status"
  end
  interval = probe.fetch("interval")
  unless interval.is_a?(Integer) && interval.positive? && [true, false].include?(probe.fetch("lazy"))
    raise ArgumentError, "invalid Z01 probe interval or lazy setting"
  end
end

def add_airports(config, groups, total, profile)
  return if groups.any? { |group| group["name"] == AIRPORTS }

  probe = profile.fetch("airport-probe").slice("url", "interval", "tolerance", "lazy")
  check_probe(probe)
  quota = groups.find { |group| group["name"] == TRAFFIC }
  names = config.fetch("proxies", []).map { |node| node.fetch("name") }
  names -= quota.fetch("proxies", []) if quota
  classifiers = profile.fetch("airports")
  airports = classifiers.filter_map do |name, label|
    members = names.select { |node| node.downcase.include?(label.downcase) }
    next if members.empty?

    { "name" => name, "type" => "url-test", "proxies" => members }.merge(probe)
  end
  return if airports.size < 2

  selector = { "name" => AIRPORTS, "type" => "select", "proxies" => airports.map { |group| group.fetch("name") } }
  total["proxies"] = [AIRPORTS, *total.fetch("proxies")].uniq
  groups.insert(groups.index(total) + 1, selector, *airports)
end

def write_config(path, config)
  staging = "#{path}.z01.#{$$}"
  staged = false
  mode = File.stat(path).mode & 0o777
  File.open(staging, File::WRONLY | File::CREAT | File::EXCL, mode) do |file|
    staged = true
    file.chmod(mode)
    file.write(YAML.dump(config))
  end
  File.rename(staging, path)
ensure
  File.unlink(staging) if staged && File.exist?(staging)
end

if ARGV.size != 2
  abort "Usage: ruby scripts/apply-z01.rb CONFIG.yaml Profiles/Z01.yaml"
end

path, profile_path = ARGV
begin
  config = YAML.safe_load_file(path, aliases: true)
  profile = YAML.safe_load_file(profile_path)
  groups = config.fetch("proxy-groups")
  index = groups.to_h { |group| [group.fetch("name"), group] }
  definitions = profile.fetch("service-probes")
  total = index[TOTAL]
  unless total && total["type"] == "select" && definitions.all? { |name, _| index.dig(name, "type") == "select" }
    warn "Z01 profile skipped: required select groups are missing"
    exit 3
  end

  defaults = profile.fetch("service-defaults").slice("interval", "timeout", "lazy")
  timeout = defaults.fetch("timeout")
  raise ArgumentError, "invalid Z01 probe timeout" unless timeout.is_a?(Integer) && timeout.positive?

  original = YAML.dump(config)
  definitions.each do |name, probe|
    settings = defaults.merge(probe.slice("url", "expected-status"))
    check_probe(settings)
    settings.fetch("expected-status")
    index.fetch(name).merge!(settings)
  end
  add_airports(config, groups, total, profile)
  write_config(path, config) if YAML.dump(config) != original
rescue Psych::Exception, KeyError, TypeError, ArgumentError, NoMethodError
  abort "Unable to apply Z01 profile: invalid template or Clash YAML"
end
