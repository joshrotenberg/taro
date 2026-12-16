//! Line editing for the REPL, with rustyline: cursor movement, history kept between
//! sessions in `~/.taro_history`, and the bracket that matches the one at the cursor shown
//! in bold.
use std::{
    borrow::Cow,
    env,
    io::{self, IsTerminal},
    path::PathBuf,
    sync::{OnceLock, mpsc},
    thread,
};

use rustyline::{
    Config, Editor, Helper,
    completion::Completer,
    error::ReadlineError,
    highlight::{CmdKind, Highlighter, MatchingBracketHighlighter},
    hint::Hinter,
    history::DefaultHistory,
    validate::Validator,
};

/// What one request for a line gave.
pub enum Line {
    Text(String),
    /// Ctrl-C.
    Interrupted,
    /// Ctrl-D on an empty line.
    End,
    Failed(String),
}

/// Whether there is a person to edit lines for: both ends are a terminal.
pub fn terminal() -> bool {
    io::stdin().is_terminal() && io::stdout().is_terminal()
}

struct Brackets(MatchingBracketHighlighter);

impl Completer for Brackets {
    type Candidate = String;
}
impl Hinter for Brackets {
    type Hint = String;
}
impl Validator for Brackets {}
impl Highlighter for Brackets {
    fn highlight<'l>(&self, line: &'l str, pos: usize) -> Cow<'l, str> {
        self.0.highlight(line, pos)
    }
    fn highlight_char(&self, line: &str, pos: usize, kind: CmdKind) -> bool {
        self.0.highlight_char(line, pos, kind)
    }
}
impl Helper for Brackets {}

/// The editor lives on its own thread, so that a wait for a line does not stop the tasks a
/// program left running.
struct Reader {
    prompts: mpsc::Sender<String>,
    lines: async_channel::Receiver<Line>,
}

static READER: OnceLock<Reader> = OnceLock::new();

fn history_file() -> Option<PathBuf> {
    env::home_dir().map(|home| home.join(".taro_history"))
}

fn edit(requests: mpsc::Receiver<String>, replies: async_channel::Sender<Line>) {
    let config = Config::builder().max_history_size(1000).map(|c| c.build());
    let editor = config.and_then(Editor::<Brackets, DefaultHistory>::with_config);
    let mut editor = match editor {
        Ok(editor) => editor,
        Err(error) => {
            for _ in requests {
                if replies
                    .send_blocking(Line::Failed(error.to_string()))
                    .is_err()
                {
                    break;
                }
            }
            return;
        }
    };
    editor.set_helper(Some(Brackets(MatchingBracketHighlighter::new())));
    let history = history_file();
    if let Some(path) = &history {
        // There is no file before the first session.
        let _ = editor.load_history(path);
    }
    for prompt in requests {
        let line = match editor.readline(&prompt) {
            Ok(text) => {
                let added = !text.trim().is_empty()
                    && editor.add_history_entry(text.as_str()).unwrap_or(false);
                if let (true, Some(path)) = (added, &history) {
                    // A history that cannot be written is not worth stopping the session.
                    let _ = editor.append_history(path);
                }
                Line::Text(text)
            }
            Err(ReadlineError::Interrupted) => Line::Interrupted,
            Err(ReadlineError::Eof) => Line::End,
            Err(error) => Line::Failed(error.to_string()),
        };
        if replies.send_blocking(line).is_err() {
            break;
        }
    }
}

/// Shows `prompt` and waits for a line, without its newline.
pub async fn read(prompt: String) -> Line {
    let reader = READER.get_or_init(|| {
        let (prompts, requests) = mpsc::channel();
        let (replies, lines) = async_channel::bounded(1);
        thread::spawn(move || edit(requests, replies));
        Reader { prompts, lines }
    });
    let stopped = || Line::Failed("the line editor stopped".to_string());
    if reader.prompts.send(prompt).is_err() {
        return stopped();
    }
    reader.lines.recv().await.unwrap_or_else(|_| stopped())
}
