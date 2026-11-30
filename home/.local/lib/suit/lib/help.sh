# help.sh: colorized help. Colors only when stdout is a terminal.

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  C_B=$'\e[1m'
  C_D=$'\e[2m'
  C_G=$'\e[32m'
  C_C=$'\e[36m'
  C_R=$'\e[0m'
else
  C_B=""
  C_D=""
  C_G=""
  C_C=""
  C_R=""
fi

suit_help() {
  cat <<HELP
${C_B}suit${C_R} - compose capabilities into containers and hand them to AI agents

${C_B}Usage${C_R}
  ${C_G}suit${C_R} [run] [capability...] [dir] [flags]   start an agent in a container
  ${C_G}suit${C_R} <command> [args]

${C_B}Commands${C_R}
  ${C_C}run${C_R}        start an agent (the default, 'run' can be left out)
  ${C_C}mix${C_R}        build an image for a set of capabilities:  suit mix [-a agent] <capability>...
  ${C_C}list${C_R}       show agents, capabilities, roles and built images
  ${C_C}remove${C_R}     delete a mix:  suit remove [-a agent] <capability>...
  ${C_C}rebuild${C_R}    rebuild images:  suit rebuild [--fresh] [all|base|proxy|mixes|<agent>]
             ${C_D}(default: all; --fresh skips the build cache so packages update)${C_R}
  ${C_C}plan${C_R}       plans:  suit plan [-C dir] [ls [all|<status>] | review <id> | approve <id>|all | auto-approve [on [--for 8h]|off] | run <id> | stop <id> | log <id> [--full] [-n N] [-f] | archive [days]]
  ${C_C}dispatch${C_R}   run queued and approved plans by themselves:  suit dispatch [dir...]
             suit dispatch status | stop [--now] | start | pause | resume   ${C_D}(start: the systemd user service)${C_R}
             suit dispatch release <agent>[/<provider>] [--requeue]   ${C_D}(end a hold: usage limit, failures in a row)${C_R}
  ${C_C}doctor${C_R}     check that the setup is working and safe:  suit doctor [--deep]
  ${C_C}help${C_R}       this text

${C_B}Run flags${C_R}
  ${C_C}-w${C_R}, --rw          mount the project writable (the default is read-only; -r, --ro forces that)
  ${C_C}-a${C_R}, --agent NAME  which agent to start (default: ${SUIT_RUNNER})
  ${C_C}-m${C_R}, --model M     model for the agent (claude: sonnet, opus...; opencode: provider/model)
  ${C_C}-e${C_R}, --effort E    thinking effort (claude: low..max; opencode: a variant of the model)
                      interactive opencode ignores -m/-e: pick the model with /models
  ${C_C}-n${C_R}, --net MODE    network: model (only the agent's model and SUIT_NET_ALLOW),
                      open (internet) or none (default: ${SUIT_NET})
  ${C_C}--as${C_R} ROLE         a prepared agent: adds the role's instructions and its defaults
                      (agent, model, mode...; your flags win). Roles: see suit list
  ${C_C}-x${C_R}, --exec        run a command in the container instead of the agent (bare -x gives a shell)
  ${C_C}-R${C_R}, --ro-dir P    keep sub-path P read-only inside a writable project
  ${C_C}-W${C_R}, --rw-dir P    make sub-path P writable inside a read-only project
  ${C_C}--${C_R}                everything after goes to the agent, or is the command with -x

  Words before the directory that name a capability are taken as capabilities,
  so a folder called 'python' must be given as ./python.

${C_B}Examples${C_R}
  suit ~/box                        read-only session in ~/box
  suit openscad pdf ~/box -w        writable session with two capabilities (build them first: suit mix openscad pdf)
  suit -x openscad -- openscad --version
  suit --as planner ~/box           a planner: writes plans for other agents and checks their work
  suit --as fanout ~/box            the same, but splits the work into as many parallel plans as it can

${C_D}Settings: ${SUIT_CONFIG:-~/.config/suit}/suit.env   Data: ${SUIT_DATA:-~/.local/share/suit}${C_R}
HELP
}
