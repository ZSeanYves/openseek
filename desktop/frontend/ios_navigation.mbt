///|
fn IOSConsole::catalog(
  self : IOSConsole,
  model : Model,
  input : @sidebar.Input,
  roster : RemoteRoster,
  emit : @cmd.Emit[Msg],
) -> Json {
  fn register(group : String, id : String, cmd : @cmd.Cmd) {
    self.navigation[(group, id)] = cmd
  }
  let dispatcher : SidebarDispatcher = { emit, }
  let tools : Array[Json] = []
  fn tool(id : String, title : String, msg : Msg) {
    tools.push({ "id": id, "title": title, "enabled": true })
    register("tool", id, emit(msg))
  }
  if input.skills_available {
    tool("skills", @sidebar_messages.text(model.locale, Skills), OpenSkills)
  }
  if input.has_host {
    tool(
      "scheduled",
      @sidebar_messages.text(model.locale, Scheduled),
      OpenSchedules,
    )
  }
  tool(
    "settings",
    @sidebar_messages.text(model.locale, Settings),
    OpenSettingsAt(General),
  )
  let mut can_create = false
  let mut can_import = false
  let mut can_retry = false
  let mut notice = ""
  for section in input.chat_sections {
    if section.action
      is Some({ intent: NewCloudConversation, disabled: false, .. }) {
      can_create = true
      register("newCloud", "", dispatcher.section_action(NewCloudConversation))
    }
    for action in section.secondary_actions {
      if action is ImportConversation(disabled=false) {
        can_import = true
        register(
          "importCloud",
          "",
          dispatcher.section_action(ImportCloudConversation),
        )
      }
    }
    for entry in section.entries {
      if entry
        is Placeholder(
          {
            label,
            action: Some({ intent: RefreshCloudConversations, disabled, .. }),
            ..
          },
        ) {
        notice = label
        can_retry = !disabled
        if !disabled {
          register(
            "retry",
            "",
            dispatcher.section_action(RefreshCloudConversations),
          )
        }
      }
    }
  }
  let projects : Array[Json] = []
  let live : Set[String] = Set([])
  let mut in_workspace = !model.cloud_selected()
  for section in input.work_sections {
    for entry in section.entries {
      guard entry is Project(project) &&
        @interop.ChannelId::from_uri_authority(project.id.channel)
        is Some(Remote(device)) &&
        !(model.device_state(Remote(device))
        is Some({ bridge: HostIncompatible, .. })) else {
        continue
      }
      // The channel and path distinguish identically named projects on different computers.
      let id = Json::array([Json(project.id.channel), Json(project.id.root)]).stringify()
      live.insert(id)
      let limit = self.limits.get(id).unwrap_or(@project.PreviewLimit)
      let chats : Array[Json] = []
      let mut more = false
      for index, row in project.conversations {
        if index >= limit && !@project.stays_visible(row) {
          more = true
          continue
        }
        let chat = Json::array([
          Json(row.id.channel),
          Json(row.id.conversation),
          ios_string(row.id.root),
        ]).stringify()
        chats.push({
          "id": chat,
          "channel": row.id.channel,
          "title": row.label,
          "current": row.active,
          "enabled": row.openable,
        })
        if row.openable {
          register("chat", chat, dispatcher.conversation_open(row.id))
        }
      }
      if project.can_start {
        register("newWork", id, dispatcher.project_new(project.id))
      }
      if more {
        register(
          "more",
          id,
          @cmd.custom_cmd(_ => {
            self.limits[id] = @project.next_preview_limit(
              limit,
              project.conversations,
            )
            self.source = None
            (self.redraw)()
          }),
        )
      }
      in_workspace = in_workspace || project.activation is Some(_)
      projects.push({
        "id": id,
        "title": project.label,
        "channel": project.id.channel,
        "current": project.activation is Some(_),
        "chats": chats,
        "canCreate": project.can_start,
        "hasMore": more,
      })
    }
  }
  self.limits.retain((id, _) => live.contains(id))
  let remote : Json = {
    "devices": roster.devices,
    "loading": roster.loading,
    "error": roster.error,
    "projects": projects,
  }
  let account = input.account
  {
    "tools": tools,
    "remote": remote,
    "canCreate": can_create,
    "canImport": can_import,
    "notice": notice,
    "canRetry": can_retry,
    "account": account.map_or("", a => a.login),
    "avatar": ios_string(account.map(a => a.avatar)),
    "inWorkspace": in_workspace,
  }
}
