# --- [OPERATIONS] -----------------------------------------------------------------------

def table($align):
    (.[0] | keys_unsorted) as $keys
    | [["[INDEX]", ($keys[] | "[\(ascii_upcase)]")], [":-:", ($keys[] | $align[.] // ":-")]]
        + [to_entries[] | ["[\(.key + 1 | if . < 10 then "0\(.)" end)]", .value[$keys[]]]]
    | [transpose[]
            | map(tostring | split("|") | join("\\|"))
            | (map(length) | max) as $width
            | .[1] as $rule
            | {":-": 0, ":-:": 0.5, "-:": 1}[$rule] as $shift
            | .[1] = ($rule | split("-") | join("-" * ($width - ($rule | length) + 1)))
            | map(($width - length) as $gap | ($gap * $shift | floor) as $left | " " * $left + . + " " * ($gap - $left))]
    | transpose
    | map("| \(join(" | ")) |")
    | join("\n");

def iec:
    if . < 1024 then "\(.) B"
    else . as $bytes
        | last(1, 2, 3 | select($bytes * 10 / pow(1024; . - 1) | round >= 10240)) as $exponent
        | ($bytes * 10 / pow(1024; $exponent) | round) as $tenths
        | "\($tenths / 10 | floor).\($tenths % 10) \(["B", "KiB", "MiB", "GiB"][$exponent])"
    end;

def duration:
    def zero_pad: if . < 10 then "0\(.)" end;
    round
    | if . < 60 then "\(.)s"
      elif . < 3600 then "\(. / 60 | floor)m \(. % 60 | zero_pad)s"
      else "\(. / 3600 | floor)h \(. % 3600 / 60 | floor | zero_pad)m" end;
