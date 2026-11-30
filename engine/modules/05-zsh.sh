# sourced from workstation.sh; shares the engine's execution state.
if module zsh; then
  install_packages zsh zsh-autosuggestions zsh-syntax-highlighting starship zoxide fzf direnv atuin tealdeer thefuck
  put "$HOME/.zshrc" 600 <<EOF
# Debian Security Workstation — preserves original vi editing and arrow history search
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
  # Use the selected desktop's accent palette for the shell too.
  case "$THEME" in
    terminal) prompt_frame=green; prompt_path=green; prompt_accent=cyan;;
    minimal) prompt_frame=blue; prompt_path=cyan; prompt_accent=white;;
    *) prompt_frame=red; prompt_path=green; prompt_accent=cyan;;
  esac
  put "$HOME/.config/starship.toml" 644 <<EOF
# Matthew Farrell-inspired command station: dark base, vivid neon accents.
add_newline = true
format = "[┌](bold $prompt_frame)\$username\$hostname[ at ](dimmed white)\$directory\$git_branch\$git_status\n[└](bold $prompt_frame)\$character"
right_format = '\$cmd_duration\$time'

[username]
show_always = true
format = '[\$user](bold $prompt_path)'

[hostname]
ssh_only = false
format = '[@\$hostname](bold $prompt_path)'

[directory]
style = 'bold $prompt_accent'
truncation_length = 4
truncate_to_repo = false

[git_branch]
format = ' [ \$branch](bold purple)'

[git_status]
style = 'bold red'

[cmd_duration]
min_time = 0
show_milliseconds = true
format = '[took \$duration](bold yellow) '

[time]
disabled = false
time_format = '%H:%M:%S'
format = '[\$time](dimmed white)'

[character]
success_symbol = '[❯](bold $prompt_path)'
error_symbol = '[❯](bold red)'
vimcmd_symbol = '[❮](bold $prompt_accent)'
EOF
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

