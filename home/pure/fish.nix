{ config
, lib
, ...
}: {
  programs.fish = {
    enable = true;

    # Prefer abbreviations over aliases so modules that ship fish aliases (eza
    # defines ls/ll/la/lla/lt) emit visible, editable prompt expansions instead.
    preferAbbrs = true;

    shellAbbrs = {
      s = "sudo";
    } // lib.optionalAttrs config.programs.bat.enable {
      # Keep `cat` behaving like cat in pipelines, but with syntax highlighting
      # when someone reads the output; `catp` pages through bat itself.
      cat = "bat --paging=never";
      catp = "bat";

      gb = "git branch -v";
      gs = "git status --short";
      gd = "git diff";
      gl = "git log --oneline --graph";

      js = "jj status";
      jn = "jj new";
      jde = "jj describe";
      jdi = "jj diff";

      nd = "nix develop .# --log-format bar-with-logs";
      sc  = "systemctl";
      scu = "systemctl --user";
      jc  = "journalctl";
      jcu = "journalctl --user";
    };

    interactiveShellInit = ''
      fish_vi_key_bindings insert

      set fish_cursor_default     block      blink
      set fish_cursor_insert      line       blink
      set fish_cursor_replace_one underscore blink
      set fish_cursor_visual      block

      # ===== 语法高亮配色 =====
      set -U fish_color_command       brblue          # 命令名 + sudo/precommand (粗体蓝)
      set -U fish_color_keyword       brcyan --bold   # if/for/while/function 关键字
      set -U fish_color_param         brwhite         # 普通参数 (白)
      set -U fish_color_option        bryellow        # -flag / --option (黄)
      set -U fish_color_quote         brmagenta       # "字符串" (品红)
      set -U fish_color_redirection   cyan            # > >> < 重定向
      set -U fish_color_end           brmagenta       # ; & |
      set -U fish_color_error         red --bold      # 无效命令/语法错误 (粗红)
      set -U fish_color_comment       brblack --dim   # # 注释
      set -U fish_color_operator      bryellow        # * ~ 通配/运算符
      set -U fish_color_escape        cyan            # \n \t 转义
      set -U fish_color_valid_path    --underline     # 存在路径加下划线

      # ===== 自动建议 & 选中 =====
      set -U fish_color_autosuggestion 444 --dim
      set -U fish_color_selection      white --background=brblue

      set -g fish_greeting ""
      set -g __fish_git_prompt_showdirtystate 1
      set -g __fish_git_prompt_showuntrackedfiles 1
      set -g __fish_git_prompt_showupstream auto

      source /home/${config.home.username}/fishrc.fish
    '';

    functions = {
      fish_prompt = ''
        set -l last_status $status

        # User and hostname
        set -l identity_color green

        if fish_is_root_user
          set identity_color red
        else if set -q SSH_CONNECTION
          set identity_color yellow
        end

        set -l identity (set_color $identity_color)$USER@(prompt_hostname)(set_color normal)

        # Current working directory
        set -l cwd (set_color cyan)(prompt_pwd)(set_color normal)

        # Compose left prompt
        set -l left "$identity $cwd"

        if command -q jj; and jj root >/dev/null 2>&1
            set vcs (jj log --no-pager --ignore-working-copy \
                --no-graph -r @ \
                -T 'change_id.shortest(8) ++ if(bookmarks, " " ++ bookmarks) ++ if(conflict, " !") ++ if(empty, "", " *")' \
                2>/dev/null)

            set vcs "jj:$vcs"
        else
            set vcs (fish_git_prompt 'git:%s')
        end

        if test -n "$vcs"
            set left "$left "(set_color magenta)"$vcs"(set_color normal)
        end

        # Nix development environment
        if set -q IN_NIX_SHELL
            set left "$left "(set_color blue)"[nix]"(set_color normal)
        end

        # Previous command exit status
        if test $last_status -ne 0
            set left "$left "(set_color red)"[$last_status]"(set_color normal)
        end

        # Right-aligned timestamp
        set -l clock (date '+%H:%M:%S')
        set -l mode_width 4 # Inline fish_mode_prompt: e.g. "[I] "
        set -l left_width (string length --visible -- "$left")
        set -l right_width (string length --visible -- "$clock")
        set -l padding (math "$COLUMNS - $mode_width - $left_width - $right_width")

        if test $padding -ge 1
            printf '%s%*s%s%s\n' \
                "$left" $padding "" \
                (set_color brblack)"$clock" \
                (set_color normal)
        else
            printf '%s\n' "$left"
        end

        # Command input line
        if test $last_status -eq 0
            set_color green
        else
            set_color red
        end

        if fish_is_root_user
            set_color red
            printf '# '
        else
            if test $last_status -eq 0
                set_color green
            else
                set_color red
            end

            printf '$ '
        end
        set_color normal
      '';

      fish_mode_prompt = ''
        switch $fish_bind_mode
          case default operator f F t T
            set_color --bold red
            printf '[N] '
          case insert
            set_color --bold green
            printf '[I] '
          case replace_one
            set_color --bold green
            printf '[R] '
          case replace
            set_color --bold cyan
            printf '[R] '
          case visual
            set_color --bold magenta
            printf '[V] '
        end
        set_color normal
      '';

      fish_right_prompt = ''
        return 0
      '';
    };
  };
}

