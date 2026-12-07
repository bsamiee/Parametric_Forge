# --- [OPERATIONS] -----------------------------------------------------------------------

def table($align):
    (.[0] // error("table: no rows") | keys_unsorted) as $keys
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
    else . as $n
        | last(1, 2, 3 | select($n * 10 / pow(1024; . - 1) | round >= 10240)) as $e
        | ($n * 10 / pow(1024; $e) | round) as $t
        | "\($t / 10 | floor).\($t % 10) \(["B", "KiB", "MiB", "GiB"][$e])"
    end;

def epoch: sub("\\.[0-9]+Z$"; "Z") | fromdate;

def duration:
    def pad: if . < 10 then "0\(.)" end;
    round
    | if . < 60 then "\(.)s"
      elif . < 3600 then "\(. / 60 | floor)m \(. % 60 | pad)s"
      elif . < 86400 then "\(. / 3600 | floor)h \(. % 3600 / 60 | floor | pad)m"
      else "\(. / 86400 | floor)d \(. % 86400 / 3600 | floor | pad)h" end;
