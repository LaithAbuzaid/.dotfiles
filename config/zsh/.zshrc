# Clean simple zsh config — Noir Obsidian & Blood Crimson

autoload -Uz colors && colors

PROMPT='%F{white}%~%f %F{red}❯%f '
RPROMPT=''
RPS1=''

HISTFILE=~/.zsh_history
HISTSIZE=10000
SAVEHIST=10000

setopt appendhistory
setopt sharehistory
setopt autocd
setopt interactivecomments

alias ls='ls --color=auto'
alias ll='ls -lah'
alias grep='grep --color=auto'

# Zsh plugins
source /usr/share/zsh/plugins/zsh-autosuggestions/zsh-autosuggestions.zsh
source /usr/share/zsh/plugins/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh

# Noir Obsidian & Blood Crimson highlight tokens
ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE='fg=#6E5B5E'
typeset -A ZSH_HIGHLIGHT_STYLES
ZSH_HIGHLIGHT_STYLES[command]='fg=#EAE0E0,bold'
ZSH_HIGHLIGHT_STYLES[builtin]='fg=#D91E2A,bold'
ZSH_HIGHLIGHT_STYLES[alias]='fg=#6EA87B,bold'
ZSH_HIGHLIGHT_STYLES[function]='fg=#8BA8C4'
ZSH_HIGHLIGHT_STYLES[unknown-token]='fg=#F24455,bold'
ZSH_HIGHLIGHT_STYLES[path]='fg=#A69295,underline'
ZSH_HIGHLIGHT_STYLES[single-quoted-argument]='fg=#D49B54'
ZSH_HIGHLIGHT_STYLES[double-quoted-argument]='fg=#D49B54'
ZSH_HIGHLIGHT_STYLES[comment]='fg=#6E5B5E'

eval "$(starship init zsh)"
export PATH="$HOME/.spicetify:$PATH"
