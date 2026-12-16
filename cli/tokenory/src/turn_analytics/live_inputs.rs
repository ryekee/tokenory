// [INPUT]: A main user turn and timestamped source events, including optional usage reports.
// [OUTPUT]: A terminal marker or an open turn with an independently timed generation sample.
// [POS]: Parser-local state. No raw prompts, responses, or tool arguments leave the parser.
use super::{ParseOutcome, TurnActivity};
use std::collections::HashMap;

pub(super) struct Progress {
    session: String,
    pub event: TurnActivity,
    outputs: HashMap<String, i64>,
    incomplete: bool,
}

impl Progress {
    pub fn start(session: &str, id: &str, at: Option<i64>) -> Option<Self> {
        let start_ms = at.filter(|t| *t > 0)?;
        if session.trim().is_empty() || id.trim().is_empty() {
            return None;
        }
        Some(Self {
            session: session.into(),
            event: TurnActivity {
                fast: false,
                turn_id: id.into(),
                start_ms,
                last_ms: start_ms,
                model: None,
                sample: None,
                active: true,
            },
            outputs: HashMap::new(),
            incomplete: false,
        })
    }

    pub fn touch(&mut self, at: Option<i64>) {
        if let Some(ms) = at {
            self.event.last_ms = self.event.last_ms.max(ms);
        }
    }

    pub fn model(&mut self, name: Option<&str>) {
        if let Some(name) = name
            .map(str::trim)
            .filter(|s| !matches!(*s, "" | "unknown" | "auto" | "default"))
        {
            self.event.model = Some(name.into());
        }
    }

    pub fn missing_output(&mut self) {
        self.incomplete = true;
        self.event.sample = None;
    }

    // A request may be updated in place. Only count its latest cumulative output,
    // and never advance the speed clock on a tool event or an exact replay.
    pub fn report(&mut self, id: &str, generated: Option<i64>, at: Option<i64>) {
        self.touch(at);
        let Some((output, ms)) = generated
            .filter(|n| *n >= 0)
            .zip(at)
            .filter(|(_, ms)| *ms >= self.event.start_ms && !id.is_empty())
        else {
            self.missing_output();
            return;
        };
        let old = self.outputs.insert(id.into(), output);
        if self.incomplete || old == Some(output) {
            return;
        }
        let (sum, last) = self.event.sample.unwrap_or((0, self.event.start_ms));
        let previous = old.unwrap_or(0);
        if output < previous || ms < last {
            self.missing_output();
            return;
        }
        if let Some(total) = sum.checked_add(output - previous) {
            self.event.sample = (total > 0).then_some((total, ms));
        } else {
            self.missing_output();
        }
    }

    pub fn publish(mut self, result: &mut ParseOutcome) {
        if !self.event.active
            || self
                .event
                .sample
                .is_some_and(|(_, ms)| ms <= self.event.start_ms)
        {
            self.event.sample = None;
        }
        result.observe(&self.session, self.event);
    }
}
