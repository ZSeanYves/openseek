///|
/// A settings action retains the command provided by the account or device that owns it.
pub(all) enum Control {
  Button(
    id~ : String,
    label~ : String,
    command~ : @cmd.Cmd,
    disabled~ : Bool,
    danger~ : Bool,
  )
  Link(url~ : String, label~ : String)
  Status(String, Tone)
  Value(String, success~ : Bool)
}

///|
pub(all) enum Tone {
  Neutral
  Success
  Error
  Code
}

///|
pub(all) struct Row {
  title : String
  controls : Array[Control]
  detail : String?
  stack : Bool
}

///|
pub fn row(
  title : String,
  controls : Array[Control],
  desc? : String,
  stack~ : Bool = false,
) -> Row {
  { title, controls, detail: desc, stack, }
}

///|
pub fn button(
  id : String,
  label : String,
  on_click~ : @cmd.Cmd,
  disabled~ : Bool = false,
  danger~ : Bool = false,
) -> Control {
  Button(id~, label~, command=on_click, disabled~, danger~)
}

///|
pub(all) struct Section {
  title : String
  rows : Map[String, Row]
  actions : Array[Control]
  alerts : Array[String]
}

///|
fn Control::render(self : Control) -> @html.Html {
  match self {
    Value(text, success~) =>
      @html.span(
        class=if success {
          "form-row-status success"
        } else {
          "form-row-status"
        },
        attrs=@html.Attrs::build().role("status"),
        text,
      )
    Status(text, Code) => @html.code(class="form-row-status", text)
    Status(text, tone) =>
      @html.span(
        class=match tone {
          Error => "form-row-status danger"
          Success => "form-row-status success"
          _ => "form-row-status"
        },
        text,
      )
    Button(label~, command~, disabled~, danger~, ..) =>
      @rui.button(
        variant=if danger { Destructive } else { Secondary },
        disabled~,
        on_click=command,
        label,
      )
    Link(url~, label~) =>
      @ui.button_link(href=url, target=Blank, rel="noopener noreferrer", label)
  }
}

///|
pub fn Section::render(self : Section) -> @html.Html {
  let rows : Map[String, @html.Html] = Map([])
  for key, row in self.rows {
    rows[key] = @ui.form_row(
      row.title,
      row.controls.map(Control::render),
      desc?=row.detail,
      stack=row.stack,
    )
  }
  for index, alert in self.alerts {
    rows["alert:" + index.to_string()] = @html.pre(
      class="ssh-error ssh-settings-error",
      attrs=@html.Attrs::build().role("alert"),
      alert,
    )
  }
  @ui.form_section(self.title, rows, actions=self.actions.map(Control::render))
}
