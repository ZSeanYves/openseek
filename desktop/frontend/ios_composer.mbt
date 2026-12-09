///|
extern "js" fn ios_composer_available() -> Bool =
  #| () => typeof window.consoleComposerV1?.present === "function"

///|
fn Model::ios_composer_presentation(self : Model) -> @composer.IOSPresentation {
  guard self.screen is Chat &&
    self.navigation.phase is Active &&
    !self.sidebar_open() &&
    !self.file_panel_visible() &&
    !(self.terminal_panel_visible() && self.terminal.is_maximized()) &&
    self.quote_screen() is Some(_) else {
    return Hidden
  }
  let sending = match self.selected_conversation {
    Some(CloudSelection(session~, ..))
    | Some(CloudDraftSelection(id=session, ..)) =>
      self.cloud.conversations
      .get(session)
      .map_or(false, conversation => {
        conversation.notice is None &&
        (
          conversation.sending ||
          conversation.outgoing is Some({ input: Prompt(..), .. })
        )
      })
    _ => false
  }
  Editing(sending~)
}

///|
priv struct IOSPendingPrompt {
  request : Int32
  row : @transcript_component.VisibleRow
  previous_user : CloudUserAnchor
  sequence : Int32
}

///|
#derive(Eq)
priv struct CloudUserAnchor {
  task : String?
  sequence : Int32?
}

///|
fn CloudUserAnchor::same_turn(
  self : CloudUserAnchor,
  other : CloudUserAnchor,
) -> Bool {
  self == other ||
  (self.task is Some(_) && self.task == other.task) ||
  (self.sequence is Some(_) && self.sequence == other.sequence)
}

///|
/// Prepending older turns can move a service-only row to another array
/// position. History can later link its Cloud task to an engine sequence.
fn latest_cloud_user(
  rows : Array[@transcript_component.VisibleRow],
  conversation : @cloud.Conversation,
) -> CloudUserAnchor {
  for row in rows.rev_iter() {
    if row.item.kind is User(..) {
      let sequence = row.item.sequence
      let task = conversation.records
        .rev_iter()
        .find_first(record => {
          guard record.kind == "user" else { return false }
          match sequence {
            Some(_) => record.engine_sequence == sequence
            None => Some(record.created_at) == row.item.ts
          }
        })
        .map(record => record.task_id)
      return { task, sequence, }
    }
  }
  { task: None, sequence: None, }
}

///|
/// Keep the submitted bubble across the gap between admission and history.
/// Its lifetime is the mounted conversation, including a fresh mount when a
/// local draft is promoted to a real session.
fn cloud_transcript_rows(
  conversation : @cloud.Conversation?,
  items : Array[@transcript.TranscriptItem],
  ios_preview : Ref[IOSPendingPrompt?]?,
) -> Array[@transcript_component.VisibleRow] {
  let rows = @transcript_component.VisibleRow::history(items)
  guard ios_preview is Some(preview) else { return rows }
  guard conversation is Some(conversation) && conversation.notice is None else {
    preview.val = None
    return rows
  }
  let prompt = conversation.pending_prompt()
  guard prompt is Some(_) || preview.val is Some(_) else { return rows }
  let previous_user = latest_cloud_user(rows, conversation)
  if prompt is Some((request, draft)) &&
    preview.val.map_or(true, held => held.request != request) {
    preview.val = Some({
      request,
      previous_user,
      sequence: conversation.submission_sequence,
      row: {
        identity: "ios-pending-\{request}",
        item: { kind: draft.user_item(), ts: None, sequence: None, },
        turn: None,
        streaming: false,
      },
    })
  }
  guard preview.val is Some(held) else { return rows }
  if !previous_user.same_turn(held.previous_user) ||
    (prompt is None && conversation.submission_sequence <= held.sequence) {
    if prompt is None {
      preview.val = None
    }
    return rows
  }
  [..rows, held.row]
}
