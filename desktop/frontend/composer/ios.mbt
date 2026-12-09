///|
/// The shell determines whether the chat column owns the native editing row.
#derive(Eq)
pub(all) enum IOSPresentation {
  Hidden
  Editing(sending~ : Bool)
}

///|
priv struct IOSComposer {
  run : (@cmd.Cmd) -> Unit
  sending : Bool
}

///|
priv enum IOSCommand {
  Editor(Msg)
  Parent(Action)
}

///|
extern "js" fn present_ios_composer(
  owner : String,
  state : String,
  edit : (String, () -> Unit) -> Unit,
  key : (String) -> Bool,
  activate : (String) -> Bool,
  attach : (FixedArray[@image_input.BrowserFile], (Bool) -> Unit) -> Unit,
) -> Unit =
  #| (owner, state, edit, key, activate, attach) =>
  #|   window.consoleComposerV1.present(owner, state, {edit, key, activate, attach})

///|
extern "js" fn hide_ios_composer() -> Unit =
  #| () => window.consoleComposerV1.hide()

///|
/// Each UIKit button has a fixed placement. The intent identifies what a tap
/// on that button would do in the current state, across locales.
fn ActionIntent::ios_control(self : ActionIntent) -> (String, String) {
  match self {
    SendPrompt => ("send", "send")
    RunShell => ("send", "shell")
    SendFeedback => ("send", "feedback")
    SteerRun => ("send", "steer")
    QueueInput => ("send", "queue")
    SaveQueuedInput => ("send", "saveQueue")
    StopRun => ("stop", "stop")
    SetGoal => ("goal", "setGoal")
  }
}

///|
fn IOSComposer::present(
  self : IOSComposer,
  view : View,
  locale : @i18n.Locale,
) -> Unit {
  let actions : Array[Json] = []
  let attachments : Json = if view.images is Some(_) {
    actions.push({
      "id": "attach",
      "intent": "attach",
      "label": ui(locale, AttachImages),
      "enabled": true,
    })
    {
      "accept": @image_input.picker_accept(allow_images=view.allow_images),
      "maxBytes": @image_input.MaxDocumentBytes.max(@protocol.MaxImageBytes),
    }
  } else {
    Json::null()
  }
  for action in view.actions {
    let (button, intent) = action.intent.ios_control()
    actions.push({
      "id": button,
      "intent": intent,
      "label": action.title,
      "enabled": !action.disabled,
    })
  }
  let state : Json = {
    "text": view.value,
    "placeholder": view.placeholder,
    "disabled": view.disabled,
    "sending": self.sending,
    "goal": view.goal_mode,
    "completion": view.keyboard.menu_open,
    "prediction": view.keyboard.prediction is Some(_),
    "history": view.keyboard.history is Some(_),
    "attachments": attachments,
    "actions": actions,
  }
  present_ios_composer(
    (if view.goal_mode { "goal:" } else { "message:" }) + view.owner,
    state.stringify(),
    (text, rendered) => {
      (self.run)(
        @cmd.batch([
          (view.input)(text),
          @cmd.custom_cmd(_ => rendered(), kind=@cmd.after_render),
        ]),
      )
    },
    key => {
      // UIKit forwards history arrows only at the first or last visual line.
      guard view.keyboard.command(key, plain=true, submit=key == "Enter")
        is Some(command) else {
        return false
      }
      (self.run)(command)
      true
    },
    intent => {
      for action in view.actions {
        if action.intent.ios_control().1 == intent && !action.disabled {
          (self.run)(action.command)
          return true
        }
      }
      false
    },
    (files, accepted) => {
      guard view.images is Some(emit) else { return accepted(false) }
      (self.run)(
        @cmd.batch([
          @image_input.read_files(files, allow_images=view.allow_images, emit),
          @cmd.custom_cmd(_ => accepted(true), kind=@cmd.after_render),
        ]),
      )
    },
  )
}
