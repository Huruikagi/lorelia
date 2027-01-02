use super::*;
use crate::attributes::{Operation, conditions::Engine, ledger::Ledger};
use std::collections::HashSet;

#[derive(Default)]
struct Total {
    count: u32,
    delta: i128,
    unit: String,
    last_draw: Option<String>,
    failed: bool,
}

impl Total {
    fn line(&self, rule: &Rule) -> String {
        let mut text = rule.name.clone();
        if self.count > 0 {
            text += &format!("　{}回", self.count);
            match &rule.action {
                Action::Add { .. } => text += &format!("　{:+}{}", self.delta, self.unit),
                Action::Set { label, .. } => text += &format!("　→ {label}"),
                _ => {}
            }
            if let Some(result) = &self.last_draw {
                text += &format!("　最終 {result}");
            }
        }
        if self.failed {
            text += "　残高不足で未払い";
        }
        text
    }
}

#[derive(Default)]
pub(in crate::attributes) struct Run {
    state: Snapshot,
    changed: bool,
    // The same debit must not also arrive as an explicit pay operation.
    automatic: Vec<(usize, i64, i128)>,
    postings: Vec<(usize, i64, i64, String, u32)>,
    tables: dice::Tables,
    edits: Vec<Edit>,
    private: Vec<String>,
}

impl Run {
    pub(in crate::attributes) fn start(
        db: &Connection,
        book: &str,
        world: &World,
        items: &mut [Item],
        patch: Patch,
        engine: &mut Engine,
    ) -> Result<Self> {
        let mut state = read(db, book, u32::MAX)?;
        let n = state.active.len();
        state.active.retain(|s| attached(world, &s.rule.page));
        let needs_tables = state
            .active
            .iter()
            .any(|s| matches!(s.rule.action, Action::Draw { .. }))
            || patch
                .edits
                .iter()
                .any(|e| matches!(e,Edit::Schedule(r) if matches!(r.action,Action::Draw{..})));
        let tables = if needs_tables {
            dice::load_tables(db, book, Some(u32::MAX))?
        } else {
            Default::default()
        };
        let private = state
            .active
            .iter()
            .filter(|s| !s.rule.public)
            .map(|s| s.rule.name.clone())
            .collect();
        let mut run = Run {
            changed: n != state.active.len() || !patch.edits.is_empty(),
            state,
            tables,
            private,
            automatic: vec![],
            postings: vec![],
            edits: patch.edits,
        };
        let mut draft = patch.session.lock().map_err(|_| StoryError::Storage)?;
        let end = world.timeline.at.as_str();
        if draft.corrected_at.as_deref().is_some_and(|at| at != end) {
            return Err(INVALID);
        }
        let stop = run.advance(items, end, &mut draft, engine)?;
        let at = stop.as_deref().unwrap_or(end);
        if stop.is_some() && at != end {
            engine.instruct(&mut draft, at, run.report(items, at, stop.is_some()));
            return Err(INVALID);
        }
        if stop.is_some() && !patch.paused && draft.correction.is_some() {
            return Err(INVALID);
        }
        if stop.is_some() || !draft.draws.is_empty() {
            engine.scheduled = Some(run.report(items, at, stop.is_some()));
            engine.needs_correction = (stop.is_some() && !patch.paused) || !draft.draws.is_empty();
        }
        Ok(run)
    }

    fn report(&self, items: &[Item], at: &str, pause: bool) -> String {
        serde_json::json!({"at":at,"pause":pause,"public":self.state.results,"private":self.state.hidden,
            "after":self.automatic.iter().map(|(i,_,_)|&items[*i]).collect::<Vec<_>>()}).to_string()
    }

    // An explicit date can be projected before the first generation. Never draw
    // for a tentative future, or assume that an earlier story event cannot stop it.
    pub(super) fn forecast(
        state: Snapshot,
        mut items: Vec<Item>,
        end: &str,
        engine: &mut Engine,
    ) -> Result<String> {
        if !state.active.iter().any(|s| s.rule.next.as_str() <= end)
            || state.active.iter().any(|s| {
                s.rule.next.as_str() <= end && matches!(s.rule.action, Action::Draw { .. })
            })
        {
            return Ok(String::new());
        }
        let mut run = Self {
            state,
            ..Default::default()
        };
        let stop = run.advance(&mut items, end, &mut Draft::default(), engine)?;
        let detail = run.report(&items, stop.as_deref().unwrap_or(end), stop.is_some());
        Ok(format!(
            "\n指定日時までの定期処理の試算（語り手専用）。先に別の判断が必要ならそこまで。pause:trueならこのatを越えず、停止箇所をpauseに引用。privateや非公開の項目は伏せます。\n{detail}"
        ))
    }

    fn advance(
        &mut self,
        items: &mut [Item],
        end: &str,
        draft: &mut Draft,
        engine: &mut Engine,
    ) -> Result<Option<String>> {
        let rules = &mut self.state.active;
        let mut totals: Vec<Total> = rules.iter().map(|_| Total::default()).collect();
        let mut stop = None;
        let mut ticks = 0;
        let mut last_tick: Option<String> = None;
        // Resolve all simultaneous occurrences in stable registration order.
        // A subsequent conversation at the same time must not move the clock.
        while let Some(i) = rules
            .iter()
            .enumerate()
            .filter(|(_, s)| !s.rule.next.is_empty() && s.rule.next.as_str() <= end)
            .min_by_key(|(_, s)| &s.rule.next)
            .map(|(i, _)| i)
        {
            if let Some(previous) = &last_tick
                && previous != &rules[i].rule.next
                && engine.sample(items)
            {
                stop = last_tick.take();
                break;
            }
            if stop.as_ref().is_some_and(|at| at < &rules[i].rule.next) {
                break;
            }
            ticks += 1;
            if ticks > 1_000_000 {
                return Err(INVALID);
            }
            self.changed = true;
            let rule = &rules[i].rule;
            last_tick = Some(rule.next.clone());
            if draft.skip_draws && matches!(rule.action, Action::Draw { .. }) {
                rules[i].advance();
                continue;
            }
            let total = &mut totals[i];
            if let Some(g) = &rule.when
                && !matches!(&items[rule.field(items,&g.item)?].value,AttributeValue::State{label,..} if label==&g.is)
            {
                rules[i].advance();
                continue;
            }
            let mut pause = false;
            let mut succeeded = true;
            match &rule.action {
                Action::Add { item, delta } => {
                    let index = rule.field(items, item)?;
                    let applied = match &mut items[index].value {
                        AttributeValue::Number {
                            amount,
                            unit,
                            min,
                            max,
                        } => {
                            let old = *amount;
                            *amount = amount
                                .saturating_add(*delta)
                                .clamp(min.unwrap_or(i64::MIN), max.unwrap_or(i64::MAX));
                            total.unit.clone_from(unit);
                            *amount - old
                        }
                        AttributeValue::Money { amount, currency } => {
                            total.unit.clone_from(currency);
                            let next = amount.checked_add(*delta).ok_or(INVALID)?;
                            if next < 0 {
                                total.failed = true;
                                succeeded = false;
                                pause = rule.public;
                                0
                            } else {
                                *amount = next;
                                if rule.public {
                                    if let Some((last, sum, balance, note, n)) =
                                        self.postings.last_mut()
                                        && *last == index
                                        && *note == rule.name
                                    {
                                        *sum += *delta;
                                        *balance = next;
                                        *n += 1;
                                    } else {
                                        self.postings.push((
                                            index,
                                            *delta,
                                            next,
                                            rule.name.clone(),
                                            1,
                                        ));
                                    }
                                }
                                *delta
                            }
                        }
                        _ => return Err(INVALID),
                    };
                    total.delta += i128::from(applied);
                }
                Action::Set { item, label } => {
                    let idx = rule.field(items, item)?;
                    let AttributeValue::State { label: old, .. } = &mut items[idx].value else {
                        return Err(INVALID);
                    };
                    old.clone_from(label);
                }
                Action::Event { stop } => pause = *stop,
                Action::Draw { table, stop_on } => {
                    let definition = self.tables.get(table).ok_or(INVALID)?;
                    let key = (i, rule.next.clone());
                    if !draft.draws.contains_key(&key) {
                        draft.draws.insert(key.clone(), definition.pick()?);
                    }
                    let (value, result) = &draft.draws[&key];
                    pause = stop_on.as_ref() == Some(result);
                    total.last_draw = Some(format!("{result}（出目{value}）"));
                }
            }
            if succeeded {
                total.count += 1;
            }
            if pause {
                stop = Some(rule.next.clone());
            }
            rules[i].advance();
        }
        if last_tick.is_some() && engine.sample(items) {
            stop = last_tick;
        }
        for (s, total) in rules.iter().zip(totals) {
            if total.count == 0 && !total.failed {
                continue;
            }
            let r = &s.rule;
            if let Action::Add { item, delta } = &r.action {
                self.automatic
                    .push((r.field(items, item)?, *delta, total.delta));
            }
            if r.public {
                self.state.results.push(total.line(r));
            } else {
                self.state.hidden.push(total.line(r));
            }
        }
        rules.retain(|s| !s.rule.next.is_empty());
        Ok(stop)
    }

    pub(in crate::attributes) fn duplicate(&self, index: usize, delta: i64) -> bool {
        self.automatic
            .iter()
            .any(|(i, one, total)| *i == index && (*one == delta || *total == i128::from(delta)))
    }

    pub(in crate::attributes) fn check(&self, items: &[Item], ops: &[Operation]) -> Result<()> {
        for op in ops {
            if let Operation::Add { id, delta } = op
                && let Some(i) = items.iter().position(|a| a.id == *id)
                && self.duplicate(i, *delta)
            {
                return Err(INVALID);
            }
        }
        Ok(())
    }

    pub(in crate::attributes) fn post(&self, ledger: &mut Ledger<'_>) {
        for (i, delta, balance, note, count) in &self.postings {
            let label = if *count > 1 {
                format!("{note}（{count}回）")
            } else {
                note.clone()
            };
            ledger.record(*i, *delta, *balance, &label, false);
        }
    }

    pub(in crate::attributes) fn save(
        mut self,
        db: &Connection,
        scene: i64,
        world: &World,
        items: &[Item],
        public: [&str; 3],
        private: &mut Vec<String>,
    ) -> Result<()> {
        let rules = &mut self.state.active;
        if self.edits.len() > 8 {
            return Err(INVALID);
        }
        let mut seen = HashSet::new();
        for edit in self.edits {
            let (page, name) = match &edit {
                Edit::Schedule(r) => (&r.page, &r.name),
                Edit::Cancel { page, name } => (page, name),
            };
            if !seen.insert((page.clone(), name.clone())) {
                return Err(INVALID);
            }
            let existing = rules
                .iter()
                .position(|s| s.rule.page == *page && s.rule.name == *name);
            match edit {
                Edit::Cancel { .. } => {
                    rules.remove(existing.ok_or(INVALID)?);
                }
                Edit::Schedule(rule) => {
                    rule.validate(world, items, &self.tables)?;
                    let anchor = rule.next[8..10].parse().map_err(|_| INVALID)?;
                    let next = Scheduled {
                        rule: *rule,
                        anchor,
                    };
                    if let Some(i) = existing {
                        rules[i] = next;
                    } else {
                        rules.push(next);
                    }
                }
            }
        }
        if rules.len() > 32 {
            return Err(INVALID);
        }
        self.private.extend(
            rules
                .iter()
                .filter(|s| !s.rule.public)
                .map(|s| s.rule.name.clone()),
        );
        if self
            .private
            .iter()
            .any(|name| public.iter().any(|text| text.contains(name)))
        {
            return Err(INVALID);
        }
        private.extend(self.private);
        if self.changed {
            let leaks = |text: &str| {
                private.iter().any(|fact| text.contains(fact))
                    || items
                        .iter()
                        .any(|a| !a.public && super::super::disclosed(a, text))
            };
            for scheduled in rules.iter().filter(|s| s.rule.public) {
                let row = scheduled.rule.describe(items)?;
                if leaks(&row.name) || leaks(&row.detail) {
                    return Err(INVALID);
                }
            }
            if self.state.results.iter().any(|text| leaks(text)) {
                return Err(INVALID);
            }
            let data = serde_json::to_string(&self.state).map_err(|_| StoryError::Storage)?;
            db.execute(
                "INSERT INTO scene_recurring(scene,data) VALUES(?1,?2)",
                params![scene, data],
            )?;
        }
        Ok(())
    }
}
