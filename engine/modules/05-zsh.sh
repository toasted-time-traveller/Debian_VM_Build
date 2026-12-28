# sourced from workstation.sh; shares the engine's execution state.
if module zsh; then
  install_packages zsh zsh-autosuggestions zsh-syntax-highlighting starship zoxide fzf direnv atuin tealdeer thefuck
  zsh_config=$(cat <<EOF
# Debian Security Workstation — preserves original vi editing and arrow history search
# User-level tools (artex-ctl, pipx apps such as vol) live in ~/.local/bin; keep it on PATH once, first.
[[ -d \$HOME/.local/bin ]] && path=(\$HOME/.local/bin \${path:#\$HOME/.local/bin})
HISTFILE=~/.histfile
HISTSIZE=50000
SAVEHIST=50000
setopt nomatch notify
unsetopt autocd beep extendedglob
bindkey -v
zstyle :compinstall filename '$HOME/.zshrc'
autoload -Uz compinit
compinit
if (( \$+commands[starship] )); then eval "\$(starship init zsh)"; fi
if (( \$+commands[zoxide] )); then eval "\$(zoxide init zsh)"; fi
[[ -r /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh ]] && source /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh
autoload -Uz up-line-or-beginning-search down-line-or-beginning-search
zle -N up-line-or-beginning-search
zle -N down-line-or-beginning-search
bindkey '^[[A' up-line-or-beginning-search
bindkey '^[[B' down-line-or-beginning-search
bindkey -M emacs \$'\\eOA' up-line-or-beginning-search
bindkey -M emacs \$'\\e[A' up-line-or-beginning-search
bindkey -M emacs \$'\\eOB' down-line-or-beginning-search
bindkey -M emacs \$'\\e[B' down-line-or-beginning-search
bindkey -M viins \$'\\eOA' up-line-or-beginning-search
bindkey -M viins \$'\\e[A' up-line-or-beginning-search
bindkey -M viins \$'\\eOB' down-line-or-beginning-search
bindkey -M viins \$'\\e[B' down-line-or-beginning-search
alias myports='ss -tulpen'
alias listen='sudo tcpdump -i any'
alias scanme='nmap -sV -sC'
alias bat='batcat'
if (( \$+commands[direnv] )); then eval "\$(direnv hook zsh)"; fi
if (( \$+commands[atuin] )); then
  if atuin init zsh --help 2>&1 | grep -q -- '--disable-up-arrow'; then
    eval "\$(atuin init zsh --disable-up-arrow)"
  fi
fi
# fzf's optional widgets are not activated automatically: the original
# custom prefix-history arrows must remain untouched.
# Keep syntax highlighting LAST after every widget and binding.
[[ -r /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh ]] && source /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
EOF
)
  if ((DRY_RUN)); then
    say 'Would validate and write Zsh configuration'
  else
    candidate=$(mktemp)
    if [[ -f $HOME/.zshrc ]] && { grep -q '^# BEGIN WORKSTATION MANAGED ZSH$' "$HOME/.zshrc" || ! grep -q '^# Debian Security Workstation' "$HOME/.zshrc"; }; then
      awk '/^# BEGIN WORKSTATION MANAGED ZSH$/ {skip=1; next} /^# END WORKSTATION MANAGED ZSH$/ {skip=0; next} !skip {print}' "$HOME/.zshrc" > "$candidate"
    fi
    printf '\n# BEGIN WORKSTATION MANAGED ZSH\n%s\n# END WORKSTATION MANAGED ZSH\n' "$zsh_config" >> "$candidate"
    if command -v zsh >/dev/null && zsh -n "$candidate"; then
      put "$HOME/.zshrc" 600 < "$candidate"
    else fail 'Zsh configuration validation failed; original retained.'; fi
    rm -f -- "$candidate"
  fi
  starship_config=$(cat <<EOF
# Functional Starship configuration. Terminal colours are not modified.
add_newline = true
format = '\$username\$hostname \$directory\$git_branch\$git_status \$character'
right_format = '\$cmd_duration\$time'

[username]
show_always = true
format = '\$user'

[hostname]
ssh_only = false
format = '@\$hostname'

[directory]
truncation_length = 4
truncate_to_repo = false

[git_branch]
format = ' \$branch'

[git_status]

[cmd_duration]
min_time = 0
show_milliseconds = true
format = 'took \$duration '

[time]
disabled = false
time_format = '%H:%M:%S'
format = '\$time'

[character]
success_symbol = '❯'
error_symbol = '❯'
vimcmd_symbol = '❮'
EOF
)
  if ((DRY_RUN)); then
    say 'Would validate and write Starship configuration'
  else
    candidate=$(mktemp)
    printf '%s\n' "$starship_config" > "$candidate"
    if command -v starship >/dev/null && STARSHIP_CONFIG="$candidate" starship prompt > /dev/null 2>"$candidate.err" && STARSHIP_CONFIG="$candidate" starship prompt --right > /dev/null 2>>"$candidate.err" && [[ ! -s $candidate.err ]]; then
      put "$HOME/.config/starship.toml" 644 <<< "$starship_config"
    else
      cat "$candidate.err" >&2
      fail 'Starship prompt validation failed; existing configuration retained.'
    fi
    rm -f -- "$candidate" "$candidate.err"
  fi
  if command -v zsh >/dev/null; then
    zshpath="$(command -v zsh)"
    if grep -Fxq "$zshpath" /etc/shells; then
      if [[ $(getent passwd "$(id -un)" | cut -d: -f7) != "$zshpath" ]]; then
        if ((DRY_RUN)); then say "Would change login shell to $zshpath";
        elif [[ $MODE == automatic ]]; then
          if ! sudo usermod -s "$zshpath" "$(id -un)"; then manual "Change login shell manually: chsh -s $zshpath"; fi
        elif ! chsh -s "$zshpath"; then manual "Change login shell manually: chsh -s $zshpath"; fi
      fi
    else manual "zsh missing from /etc/shells; login shell unchanged"; fi
  else manual 'Install zsh, then set it as login shell.'; fi
  manual 'Log out and back in to activate Zsh as login shell.'
  mark_complete zsh
fi

