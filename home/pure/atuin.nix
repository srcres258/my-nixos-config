{ ... }: {
  programs.atuin = {
    enable = true;
    enableFishIntegration = true;

    flags = [
      "--disable-up-arrow"
    ];

    settings = {
      auto_sync = false;
      search_mode = "fuzzy";
      filter_mode = "global";
      style = "compact";
      inline_height = 15;
      enter_accept = false;
    };
  };

  programs.fzf.historyWidget.fish.command = "";
}

