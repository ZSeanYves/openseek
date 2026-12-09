///|
priv struct NavigationNotice {
  message : String
  loading : Bool
  unavailable : Bool
  retry : Bool
}

///|
fn Model::route_notice(model : Model) -> NavigationNotice? {
  if model.is_console_gated() &&
    !model.cloud_selected() &&
    !(model.navigation.phase is Invalid) {
    return None
  }
  let cloud = model.navigation.location.map_or(false, location => {
    location.target.is_cloud()
  })
  if cloud && model.account is None && model.navigation.phase is Waiting {
    return None
  }
  let message = match model.navigation.phase {
    Active => return None
    Waiting | PreparingNew => shell_text(model.locale, NavigationLoading)
    Missing => shell_text(model.locale, NavigationMissing)
    Invalid => shell_text(model.locale, NavigationInvalid)
    Failed(message) => message
  }
  Some({
    message,
    loading: model.navigation.phase is (Waiting | PreparingNew),
    unavailable: model.navigation.phase is (Missing | Invalid),
    retry: !cloud && model.navigation.phase is (Failed(_) | Missing),
  })
}

///|
fn navigation_notice(dispatch : @cmd.Emit[Msg], model : Model) -> @html.Html? {
  guard model.route_notice() is Some(notice) else { return None }
  let attrs = @html.Attrs::build().aria_busy(notice.loading.to_string())
  Some(
    @html.section(
      class="navigation-notice management-page",
      attrs=if notice.unavailable {
        attrs.data_set("route-unavailable", "")
      } else {
        attrs
      },
      [
        @html.p(notice.message),
        if notice.retry {
          @rui.button(
            variant=Ghost,
            on_click=dispatch(Navigation(Retry)),
            shell_text(model.locale, NavigationRetry),
          )
        } else {
          @html.div(@html.nothing)
        },
      ],
    ),
  )
}
