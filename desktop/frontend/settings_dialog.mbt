///|
fn DeviceMeta::connection_label(
  self : DeviceMeta,
  locale : @i18n.Locale,
  bridge : BridgeState?,
) -> String {
  match bridge {
    Some(Connected) => ssh_text(locale, Connected)
    Some(HostIncompatible) => @settings.text(locale, DeviceIncompatible)
    _ if !self.online => @settings.text(locale, DeviceOffline)
    Some(BridgeLost(_)) => ssh_text(locale, Disconnected)
    _ => ssh_text(locale, Connecting)
  }
}

///|
fn device_settings_form(
  dispatch : @cmd.Emit[Msg],
  locale : @i18n.Locale,
  console : ConsoleState,
  relay : Bool,
  bridges : Map[@interop.ChannelId, BridgeState],
) -> @settings_form.Section {
  let rows : Map[String, @settings_form.Row] = Map([])
  let alerts : Array[String] = []
  for meta in console.roster {
    let bridge = bridges.get(@interop.ChannelId::of_device(meta.id))
    rows[meta.id] = @settings_form.row(
      meta.name,
      [
        Value(
          meta.connection_label(locale, bridge),
          success=bridge is Some(Connected),
        ),
        ..if relay {
          [
            @settings_form.button(
              "remove",
              danger=true,
              disabled=console.device_removal is Removing(_),
              on_click=dispatch(Console(RemoveDevice(meta.id))),
              @settings.text(
                locale,
                if console.device_removal is Removing(id) && id == meta.id {
                  RemovingDevice
                } else {
                  RemoveDevice
                },
              ),
            ),
          ]
        } else {
          []
        },
      ],
    )
  }
  if rows.is_empty() {
    rows["empty"] = @settings_form.row(
      @settings.text(
        locale,
        if console.roster_sync.loading() {
          LoadingDevices
        } else {
          NoDevices
        },
      ),
      [],
    )
  }
  if console.device_removal is Failed(failure) {
    alerts.push(failure.text(locale))
  }
  if console.roster_sync is RosterFailed(failure) {
    alerts.push(failure.text(locale))
  }
  {
    title: @settings.text(locale, Devices),
    rows,
    alerts,
    actions: [
      ..if relay {
        [
          @settings_form.button(
            "add",
            on_click=dispatch(OpenAddDevice),
            @sidebar_messages.text(locale, AddDevice),
          ),
        ]
      } else {
        []
      },
      @settings_form.button(
        "refresh",
        disabled=console.busy || console.roster_sync.loading(),
        on_click=dispatch(Console(RefreshClicked)),
        @sidebar_messages.text(locale, Refresh),
      ),
    ],
  }
}

///|
fn settings_devices(
  dispatch : @cmd.Emit[Msg],
  locale : @i18n.Locale,
  console : ConsoleState,
  relay : Bool,
  bridges : Map[@interop.ChannelId, BridgeState],
) -> @html.Html {
  device_settings_form(dispatch, locale, console, relay, bridges).render()
}

///|
fn remove_device_dialog(dispatch : @cmd.Emit[Msg], model : Model) -> @html.Html {
  @rui.dialog(
    id="remove-device-dialog",
    class="dialog-size-small",
    show_close=false,
    on_cancel=dispatch(Console(CancelRemoveDevice)),
    attrs=@html.Attrs::build().aria_labelledby("remove-device-title"),
    [
      @rui.dialog_header(
        @rui.dialog_title(
          id="remove-device-title",
          @settings.text(model.locale, RemoveDevice),
        ),
      ),
      @html.div(
        match model.console.device_removal {
          Confirming(meta) => meta.name
          _ => ""
        },
      ),
      @html.div(@settings.text(model.locale, RemoveDeviceWarning)),
      @rui.dialog_footer([
        @rui.button(
          variant=Outline,
          on_click=dispatch(Console(CancelRemoveDevice)),
          @settings.text(model.locale, Cancel),
        ),
        @rui.button(
          variant=Destructive,
          on_click=dispatch(Console(ConfirmRemoveDevice)),
          @settings.text(model.locale, RemoveDevice),
        ),
      ]),
    ],
  )
}
