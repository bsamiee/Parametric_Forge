# frozen_string_literal: true

require "psych"

# --- [REFERENCES] -----------------------------------------------------------------------

def member(node, name)
  return unless node.is_a?(Psych::Nodes::Mapping)

  node.children.each_slice(2).find { |key, _| key.is_a?(Psych::Nodes::Scalar) && key.value == name }&.last
end

def steps(node)
  sequence = member(node, "steps")
  sequence.is_a?(Psych::Nodes::Sequence) ? sequence.children : []
end

source, revision = ENV.fetch("SOURCE"), ENV.fetch("REVISION")
tag = ARGV.first
reference = %r{\A(#{Regexp.escape(source)}/\.github/(?:actions|workflows)/[^@]+)@([^@]+)\z}i

# Patch scalar locations only. A YAML round trip changes expressions, anchors and block scalars.
changes = Dir[".github/workflows/*.{yml,yaml}", ".github/actions/**/action.{yml,yaml}"].filter_map do |path|
  original = File.read(path, encoding: "UTF-8")
  lines = original.lines
  refs = Psych.parse_stream(original, filename: path).children.flat_map do |document|
    jobs = member(document.root, "jobs")
    sites = steps(member(document.root, "runs"))
    sites += jobs.children.each_slice(2).flat_map { |_, job| [job, *steps(job)] } if jobs.is_a?(Psych::Nodes::Mapping)
    sites.filter_map do |site|
      value = member(site, "uses")
      next unless value.is_a?(Psych::Nodes::Scalar)

      match = reference.match(value.value)
      [value, *match.captures] if match
    end
  end

  next if refs.empty?

  refs.sort_by { |node,| [node.start_line, node.start_column] }.reverse_each do |node, name, current|
    location = "#{path}:#{node.start_line + 1}"
    abort("#{location}: #{name} differs from the locked input") unless tag || current == revision
    next unless tag

    line = lines.fetch(node.start_line)
    scalar = line[node.start_column...node.end_column]
    tail = line[node.end_column..]
    unless node.start_line == node.end_line && scalar.include?(node.value)
      abort("#{location}: expected a single-line reference")
    end

    if (ending = /\A[ \t]*(?:\#[ \t]*([^\r\n]*))?(\r?\n)?\z/.match(tail))
      note = ending[1].to_s.rstrip.sub(/\Av\d+(?:\.\d+){0,2}(?:[-+][\w.+-]+)?(?:[ \t]+|\z)/, "")
      tail = " # #{[tag, note].reject(&:empty?).join(" ")}#{ending[2]}"
    end

    lines[node.start_line] = "#{line[0...node.start_column]}#{scalar.sub(node.value, "#{name}@#{revision}")}#{tail}"
  end

  [path, original, lines.join]
end

abort("No shared action or workflow references matched") if changes.empty?
changes.each { |path, original, updated| File.write(path, updated) if original != updated }
