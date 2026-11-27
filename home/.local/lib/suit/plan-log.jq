# plan-log.jq: turns a plan's log into readable lines, for `suit plan log`.
# Run with:  jq -Rr --argjson full 0|1 -f plan-log.jq LOG
# -R reads each line as text: suit's own lines are plain text and pass through; the agent's
# lines are JSON events (claude: -p --output-format stream-json --verbose; opencode: run
# --format json). Events with nothing to show print nothing.

# short(s; n): the first n lines of s, and how many more there were
def short($s; $n):
  ($s | tostring | split("\n")) as $l
  | ($l[:$n] | join("\n")) + (if ($l | length) > $n then "\n… (\(($l | length) - $n) more lines)" else "" end);

# indent(s; p): prefix every line of s with p
def indent($s; $p): $s | split("\n") | map($p + .) | join("\n");

# out(s): a tool's output, shortened unless --full
def out($s): indent(if $full == 1 then ($s | tostring) else short($s; 3) end; "    ");

# call(name; input): one line for a tool call, the same for both agents
def call($name; $in):
  ($name | ascii_downcase) as $t
  | if $t == "bash" then "$ \($in.command)"
    elif $t == "read" then "read \($in.file_path // $in.filePath // $in.path)"
    elif $t == "edit" or $t == "multiedit" then "edit \($in.file_path // $in.filePath)"
    elif $t == "write" then "write \($in.file_path // $in.filePath)"
    elif $t == "glob" or $t == "grep" then "\($t) \($in.pattern)"
    else "\($name) \($in | tojson | .[:120])"
    end;

# claude: one event
def claude:
  if .type == "system" and .subtype == "init" then "· claude started (model \(.model))"
  elif .type == "assistant" then
    .message.content[]
    | if .type == "text" then indent(.text; "> ")
      elif .type == "tool_use" then call(.name; .input)
      elif .type == "thinking" and (.thinking // "") != "" and $full == 1 then indent(.thinking; "~ ")
      else empty
      end
  elif .type == "user" then
    .message.content[]? | select(.type? == "tool_result")
    | (if (.content | type) == "array" then (.content | map(.text? // "") | join("\n")) else .content end) as $c
    | if .is_error then "  ! error:\n" + out($c) else out($c) end
  elif .type == "result" then
    "= \(.subtype), \(.num_turns) turns, \((.duration_ms // 0) / 1000 | floor)s, $\(.total_cost_usd // 0 | . * 100 | round / 100)"
  else empty
  end;

# opencode: one event
def opencode:
  if .type == "tool_use" then
    .part as $p
    | call($p.tool; $p.state.input)
    + if $p.state.status == "error" then "\n  ! error:\n" + out($p.state.error // $p.state.output // "")
      else "\n" + out($p.state.output // "")
      end
  elif .type == "text" then indent(.part.text; "> ")
  elif .type == "step_finish" and .part.reason == "stop" then
    "= done, tokens in \(.part.tokens.input) out \(.part.tokens.output), $\(.part.cost // 0)"
  else empty
  end;

# Each line: JSON from claude (has .session_id), JSON from opencode (has .sessionID), or text.
. as $line
| (try fromjson catch null) as $e
| if ($e | type) != "object" then $line
  elif $e | has("sessionID") then $e | opencode
  else $e | claude
  end
