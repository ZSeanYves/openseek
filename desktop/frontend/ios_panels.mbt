///|
fn IOSConsole::panel(
  self : IOSConsole,
  model : Model,
  emit : @cmd.Emit[Msg],
) -> Json {
  let locale = model.locale
  if model.skills_dialog_open && model.skills_input().available() {
    let detail = model.skills_detail_dialog_open()
    let close = if detail { "back" } else { "close" }
    self.register(
      "skills",
      close,
      emit(if detail { Skills(BackToList) } else { CloseSkills }),
    )
    let tabs : Array[Json] = []
    let mut refresh : Json = Json::null()
    if !detail {
      let toolbar = model.skills.toolbar(model.skills_input(), locale)
      for tab in toolbar.tabs {
        self.register("skills", tab.id, emit(Skills(Browse(tab.section))))
        let label = tab.label + tab.count.map_or("", n => " " + n.to_string())
        tabs.push({
          "id": tab.id,
          "label": label,
          "selected": tab.selected,
          "disabled": false,
        })
      }
      if toolbar.can_refresh {
        self.register("skills", "refresh", emit(Skills(RefreshCatalog)))
      }
      refresh = {
        "id": "refresh",
        "label": toolbar.refresh,
        "disabled": !toolbar.can_refresh,
        "selected": false,
      }
    }
    return {
      "surface": if detail {
        "skillDetail"
      } else {
        "skills"
      },
      "data": {
        "detail": detail,
        "title": if detail {
          @skills.detail_title(locale)
        } else {
          @sidebar_messages.text(locale, Skills)
        },
        "close": {
          "id": close,
          "label": shell_text(locale, DismissLabel),
          "disabled": false,
          "selected": false,
        },
        "refresh": refresh,
        "tabs": tabs,
      },
    }
  }
  guard model.settings_open && !model.host_incompatible() else {
    return Json::null()
  }
  let section = model.settings_section
  let owner = model.sidebar_account()
  let sections = available_settings_sections(
    desktop=model.is_desktop,
    host=model.has_host(),
    account=model.account is Some(_),
  ).map(item => {
    let id = "section/" + item.id()
    self.register("panel", id, emit(OpenSettingsAt(item)))
    ios_settings_control(
      id,
      item.id(),
      item.label(locale),
      "button",
      selected=item == section,
    )
  })
  self.register("panel", "close", emit(CloseSettings))
  self.register("panel", "overview", emit(OpenSettingsAt(General)))
  let form = match section {
    Remote =>
      Some(
        device_settings_form(
          emit,
          locale,
          model.console,
          model.is_relay_console(),
          Map::from_array(model.devices.map(dev => (dev.channel, dev.bridge))),
        ),
      )
    Connectors if model.account is Some(_) =>
      Some(
        @connectors.settings_form(
          emit.map(msg => CloudConnectors(model.cloud.epoch, msg)),
          model.cloud_connectors,
          locale,
          cloud=true,
        ),
      )
    _ => None
  }
  let rows : Array[Json] = []
  let actions : Array[Json] = []
  let alerts : Array[String] = []
  let mut heading : String? = None
  if form is Some(form) {
    if section is Connectors {
      heading = Some(form.title)
    }
    alerts.append(form.alerts)
    for control in form.actions {
      if self.form_action(section.id(), None, control) is Some(action) {
        actions.push(action)
      }
    }
    for key, row in form.rows {
      let controls : Array[Json] = []
      let values : Array[String] = []
      let statuses : Array[Json] = []
      for control in row.controls {
        match control {
          Value(text, ..) => values.push(text)
          Status(text, tone) =>
            statuses.push({
              "text": text,
              "kind": match tone {
                Neutral => "status"
                Success => "success"
                Error => "error"
                Code => "code"
              },
            })
          _ =>
            if self.form_action(section.id(), Some(key), control)
              is Some(action) {
              controls.push(action)
            }
        }
      }
      rows.push({
        "id": key,
        "title": row.title,
        "detail": row.detail.unwrap_or(""),
        "controls": controls,
        "values": values,
        "statuses": statuses,
      })
    }
  }
  {
    "surface": "settings",
    "data": {
      "title": section.label(locale),
      "close": "close",
      "identity": {
        "name": owner.map_or("", a => a.login),
        "avatar": ios_string(owner.map(a => a.avatar)),
      },
      "section": section.id(),
      "sections": sections,
      "hosted": form is None,
      "actions": actions,
      "rows": rows,
      "alerts": alerts,
      "heading": ios_string(heading),
    },
  }
}

///|
fn ios_settings_control(
  id : String,
  source : String,
  label : String,
  kind : String,
  disabled~ : Bool = false,
  danger~ : Bool = false,
  selected~ : Bool = false,
  url~ : String? = None,
) -> Json {
  {
    "url": ios_string(url),
    "id": id,
    "sourceID": source,
    "label": label,
    "kind": kind,
    "selected": selected,
    "disabled": disabled,
    "danger": danger,
  }
}

///|
fn IOSConsole::form_action(
  self : IOSConsole,
  section : String,
  row : String?,
  control : @settings_form.Control,
) -> Json? {
  let (source, label, kind, disabled, danger, command, url) = match control {
    Button(id~, label~, command~, disabled~, danger~) =>
      (id, label, "button", disabled, danger, command, None)
    Link(url~, label~) =>
      ("authorize", label, "link", false, false, @cmd.none, Some(url))
    _ => return None
  }
  let id = Json::array([
    Json(section),
    ios_string(row),
    Json(source),
    ios_string(url),
  ]).stringify()
  if !disabled {
    self.register("panel", id, command)
  }
  Some(ios_settings_control(id, source, label, kind, disabled~, danger~, url~))
}
