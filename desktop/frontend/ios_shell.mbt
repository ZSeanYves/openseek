///|
extern "js" fn ios_shell_available() -> Bool =
  #| () => typeof globalThis.consoleShellV1?.present === "function"

///|
extern "js" fn ios_shell_crashed() -> Unit =
  #| () => window.consoleShellV1.crashed()

///|
fn ios_string(value : String?) -> Json {
  value.map_or(Json::null(), Json::string)
}

///|
extern "js" fn publish_ios_shell(
  catalog : String,
  state : String,
  perform : (String, String) -> Bool,
) -> Unit =
  #| (catalog, state, perform) => window.consoleShellV1.present(catalog, state, perform)

///|
extern "js" fn ios_open_navigation() -> Bool =
  #| () => window.consoleShellV1.openNavigation()

///|
/// These commands are rebuilt from the same inputs as the on-screen controls.
/// Only a currently offered, enabled operation can be invoked by the shell.
priv struct IOSConsole {
  commands : Map[(String, String), @cmd.Cmd]
  navigation : Map[(String, String), @cmd.Cmd]
  limits : Map[String, Int32]
  mut jump : (TranscriptSlot, @cmd.Cmd)?
  mut sidebar : (Model, @sidebar.Input)?
  mut source : (@sidebar.Input, RemoteRoster, Bool, Bool)?
  mut catalog_json : String
  mut redraw : () -> Unit
  mut account : String?
  mut run : (@cmd.Cmd) -> Unit
}

///|
fn IOSConsole::new() -> IOSConsole {
  {
    commands: Map([]),
    navigation: Map([]),
    limits: Map([]),
    account: None,
    jump: None,
    sidebar: None,
    source: None,
    catalog_json: "null",
    redraw: () => (),
    run: _ => (),
  }
}

///|
fn IOSConsole::register(
  self : IOSConsole,
  group : String,
  id : String,
  command : @cmd.Cmd,
) -> Unit {
  self.commands[(group, id)] = command
}

///|
priv suberror IOSShellModel {
  IOSShellModel(Model)
}

///|
/// The web sidebar and its native presentation consume the same projected input.
fn IOSConsole::sidebar_input(
  self : IOSConsole,
  model : Model,
) -> @sidebar.Input {
  if self.sidebar is Some((previous, input)) && physical_equal(previous, model) {
    return input
  }
  let input = model.sidebar_component_input()
  self.sidebar = Some((model, input))
  input
}

///|
fn IOSConsole::subscription(
  self : IOSConsole,
  model : Model,
  emit : @cmd.Emit[Msg],
) -> @sub.Sub {
  @sub.custom_sub("ios-shell", Local, IOSShellModel(model), (payload, scheduler) => {
    fn update(payload : Error) -> Unit {
      if payload is IOSShellModel(next) {
        self.present(next, self.sidebar_input(next), emit)
      }
    }
    self.run = command => scheduler.add(command)
    update(payload)
    Some({
      unload: _ => {
        self.commands.clear()
        self.navigation.clear()
        self.source = None
        self.sidebar = None
        self.jump = None
        self.redraw = () => ()
        self.run = _ => ()
      },
      update_tagger: update,
    })
  })
}

///|
fn IOSConsole::present(
  self : IOSConsole,
  model : Model,
  sidebar : @sidebar.Input,
  emit : @cmd.Emit[Msg],
) -> Unit {
  let account = model.cloud_account()
  if account != self.account {
    self.limits.clear()
    self.source = None
    self.account = account
  }
  self.commands.clear()
  self.redraw = () => self.present(model, sidebar, emit)
  let roster = model.remote_roster()
  let available = model.ios_has_catalog()
  let source = (sidebar, roster, available, !model.cloud_selected())
  if !(self.source is Some(previous) && previous == source) {
    self.navigation.clear()
    self.source = Some(source)
    self.catalog_json = if available {
      self.catalog(model, sidebar, roster, emit).stringify()
    } else {
      "null"
    }
  }
  let route = model.ios_route()
  let header : Array[Json] = []
  fn header_action(id : String, title : String, command : @cmd.Cmd) {
    header.push({ "id": id, "title": title })
    self.register("header", id, command)
  }
  let column = model.chat_column()
  if model.navigation.phase is Active &&
    column is (Transcript(..) | CloudTranscript(..)) {
    if model.cloud_identity() is Some(_) {
      header_action(
        "export",
        shell_text(model.locale, ExportConversation),
        emit(OpenCloudExport),
      )
    } else if model.conversation_export_command(emit) is Some(command) {
      header_action(
        "export",
        shell_text(model.locale, ExportConversation),
        command,
      )
    }
    if (!model.cloud_selected() && !model.narrow) ||
      model.cloud_header_terminal() {
      header_action(
        "terminal",
        model.terminal_toggle_label(),
        emit(Terminal(ToggleTerminal)),
      )
    }
    if !model.cloud_selected() || model.cloud_identity() is Some(_) {
      header_action(
        "overview",
        @conversation_overview.toggle_label(model.locale, model.overview_open),
        emit(ToggleOverview),
      )
    }
    if model.file_toggle_visible() {
      header_action("files", model.file_toggle_label(), emit(ToggleRightPanel))
    }
  }
  if model.console.auth is AuthSignedIn(..) &&
    !model.console.busy &&
    !model.console.roster_sync.loading() {
    self.register("refresh", "", emit(Console(RefreshClicked)))
  }
  self.register("webSidebar", "", emit(ToggleSidebar))
  let snapshot : Json = {
    "account": ios_string(account),
    "header": header,
    "route": route,
    "panel": self.panel(model, emit),
    "refreshGeneration": model.console.roster_request_generation,
    "refreshing": model.console.roster_sync.loading() || model.console.busy,
  }
  publish_ios_shell(self.catalog_json, snapshot.stringify(), (group, id) => {
    if group == "transcript" && id == "latest" {
      guard self.jump is Some((slot, command)) &&
        model.navigation.phase is Active &&
        model.transcript_slot() == Some(slot) else {
        return false
      }
      (self.run)(command)
      return true
    }
    let key = (group, id)
    let command = match self.commands.get(key) {
      Some(_) as cmd => cmd
      None => self.navigation.get(key)
    }
    guard command is Some(command) else { return false }
    (self.run)(command)
    true
  })
}

///|
fn Model::ios_has_catalog(self : Model) -> Bool {
  self.cloud_account() is Some(_) &&
  !(self.chat_column() is CloudHome) &&
  (!self.is_console_gated() || self.cloud_selected())
}

///|
fn Model::ios_route(self : Model) -> Json {
  let gated = self.is_console_gated() && !self.cloud_selected()
  let column = self.chat_column()
  let cloud_home = !gated && column is CloudHome
  let login = if gated {
    self.console.page_device is Some(_) && self.console.auth is AuthSignedOut
  } else {
    cloud_home && self.account_checked && self.account_controls.error is None
  }
  let notice = self.route_notice()
  let unavailable = notice.filter(n => n.unavailable).map(n => n.message)
  let loading = if notice is Some(notice) {
    notice.loading
  } else if gated {
    self.console.checking_device(
      self.host_incompatible(),
      self.account_controls.error is Some(_),
    )
  } else {
    column is Loading ||
    (cloud_home && !self.account_checked && self.account_controls.error is None)
  }
  let chat = !gated &&
    self.navigation.phase is Active &&
    column is (Transcript(..) | CloudTranscript(..))
  {
    "fileOpen": self.file_panel_visible(),
    "jumpLabel": @transcript_component.jump_latest_label(self.locale),
    "ready": !loading,
    "login": login && notice is None,
    "chat": chat,
    "unavailable": ios_string(unavailable),
    "menu": !gated && !cloud_home && !self.sidebar_open(),
    "compact": !self.file_panel_visible() &&
    (chat || column is LoadFailed(..) || unavailable is Some(_)),
    "inline": !gated && loading && !cloud_home,
    "editor": self.ios_composer_presentation() is Editing(..),
  }
}
