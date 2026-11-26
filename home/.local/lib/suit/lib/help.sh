# help.sh: colorized help. Colors only when stdout is a terminal.

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  C_B=$'\e[1m'; C_D=$'\e[2m'; C_G=$'\e[32m'; C_Y=$'\e[33m'; C_C=$'\e[36m'; C_R=$'\e[0m'
else
  C_B=""; C_D=""; C_G=""; C_Y=""; C_C=""; C_R=""
fi

suit_help() {
  cat <<EOF
${C_B}suit${C_R} - compose capabilities into containers and hand them to AI agents

${C_B}Usage${C_R}
  ${C_G}suit${C_R} [run] <capability>... [dir] [flags]   start an agent in a container
  ${C_G}suit${C_R} <command> [args]

${C_B}Commands${C_R}
  ${C_C}run${C_R}        start an agent (the default, 'run' can be left out)
  ${C_C}mix${C_R}        combine capabilities into one image
  ${C_C}list${C_R}       show capabilities and mixes
  ${C_C}remove${C_R}     delete a mix
  ${C_C}rebuild${C_R}    rebuild images
  ${C_C}plan${C_R}       list, review and approve plans
  ${C_C}dispatch${C_R}   start the plan dispatcher
  ${C_C}doctor${C_R}     check that the setup is working and safe
  ${C_C}help${C_R}       this text

${C_D}Settings: ${SUIT_CONFIG:-~/.config/suit}/suit.env   Data: ${SUIT_DATA:-~/.local/share/suit}${C_R}
EOF
}
