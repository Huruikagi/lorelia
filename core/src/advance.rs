//! Interpret the leading time cue against the scene's own clock. Keep the
//! literal cue in the prompt so retries and rewrites use the same request.
use crate::{Result, StoryError, timeline::month_days, valid_time};

#[derive(Debug, uniffi::Record)]
pub struct TimeCommand {
    pub label: String,
    pub activity: String,
    pub target: Option<String>,
    pub condition: Option<String>,
}

fn number(text: &str) -> Option<u32> {
    let text = text.trim();
    if !text.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    text.parse().ok()
}

fn timestamp(year: u32, month: u32, day: u32, hour: u32, minute: u32) -> Option<String> {
    let value = format!("{year:04}-{month:02}-{day:02} {hour:02}:{minute:02}");
    valid_time(&value).then_some(value)
}

fn season_month(name: &str) -> Option<u32> {
    match name {
        "春" => Some(3),
        "夏" => Some(6),
        "秋" => Some(9),
        "冬" => Some(12),
        _ => None,
    }
}

fn target(now: &str, label: &str) -> Option<String> {
    if !valid_time(now) {
        return None;
    }
    let mut year = number(&now[..4])?;
    let mut month = number(&now[5..7])?;
    let mut day = number(&now[8..10])?;
    let start = number(&now[11..13])? * 60 + number(&now[14..])?;
    let label: String = label
        .chars()
        .map(|c| match c {
            '０'..='９' => char::from(b'0' + (c as u32 - '０' as u32) as u8),
            '：' => ':',
            _ => c,
        })
        .collect();
    let raw = label.strip_suffix("まで").unwrap_or(&label).trim();
    if valid_time(raw) {
        return Some(raw.into());
    }
    if let Some(month) = season_month(raw) {
        let next = timestamp(year, month, 1, 7, 0)?;
        return if next.as_str() > now {
            Some(next)
        } else {
            timestamp(year + 1, month, 1, 7, 0)
        };
    }
    if raw.contains('月') {
        let (date, time) = raw.split_once('日')?;
        let (hour, minute) = if time.trim().is_empty() {
            ("7", "0")
        } else {
            time.trim().split_once(':')?
        };
        let (y, md) = match date.split_once('年') {
            Some((y, md)) => (number(y)?, md),
            None => (year, date),
        };
        let (m, d) = md.split_once('月')?;
        return timestamp(y, number(m)?, number(d)?, number(hour)?, number(minute)?);
    }
    let total = if matches!(raw, "翌朝" | "明朝" | "明日の朝") {
        1440 + 7 * 60
    } else {
        let duration = raw.strip_suffix('後').unwrap_or(raw);
        let (n, scale) = [
            ("日間", 1440),
            ("日", 1440),
            ("時間", 60),
            ("分間", 1),
            ("分", 1),
        ]
        .into_iter()
        .find_map(|(unit, scale)| Some((number(duration.strip_suffix(unit)?)?, scale)))?;
        u64::from(start) + u64::from(n) * scale
    };
    let mut days = total / 1440;
    while days > 0 {
        let left = u64::from(month_days(year, month) - day);
        if days <= left {
            day += days as u32;
            break;
        }
        days -= left + 1;
        day = 1;
        month += 1;
        if month == 13 {
            month = 1;
            year += 1;
            if year > 9999 {
                return None;
            }
        }
    }
    timestamp(
        year,
        month,
        day,
        (total / 60 % 24) as u32,
        (total % 60) as u32,
    )
}

// None is an ordinary prompt. A cue without a valid future target stays
// editable but cannot be submitted as dialogue by accident.
#[uniffi::export]
pub fn time_command(at: &str, text: &str) -> Option<TimeCommand> {
    let rest = text.trim_start().strip_prefix('【')?;
    let (label, activity) = rest.split_once('】').unwrap_or((rest, ""));
    let label = label.trim();
    let activity = activity.trim_start();
    if matches!(label, "台詞" | "行動" | "心の声" | "自由") {
        return None;
    }
    let raw = label.strip_suffix("まで").unwrap_or(label).trim();
    let after_number = raw
        .trim_start_matches(|c: char| c.is_ascii_digit() || ('０'..='９').contains(&c))
        .trim_start();
    let dated = matches!(raw, "翌朝" | "明朝" | "明日の朝")
        || season_month(raw).is_some()
        || (raw != after_number
            && (after_number.is_empty()
                || after_number
                    .starts_with(['年', '月', '日', '時', '分', '-', ':', '：', '/', '.'])));
    if !dated && !label.ends_with("まで") {
        return None;
    }
    let complete = valid_time(at)
        && rest.contains('】')
        && !activity.starts_with('【')
        && !label.contains(['【', '\n', '\r'])
        && label.chars().count() <= 120;
    let condition = (complete && !dated && !raw.is_empty()).then(|| raw.to_owned());
    let target = if complete {
        target(at, label).filter(|value| value.as_str() > at)
    } else {
        None
    };
    Some(TimeCommand {
        label: label.into(),
        activity: activity.into(),
        target,
        condition,
    })
}

#[derive(Debug)]
pub(crate) enum AdvanceTarget {
    At(String),
    Event,
}

pub(crate) fn guide(
    at: &str,
    prompt: &str,
    instructions: &mut String,
) -> Result<Option<AdvanceTarget>> {
    let Some(cue) = time_command(at, prompt) else {
        return Ok(None);
    };
    instructions.push_str(r#"
今回の入力先頭の【…】は作中時間を進める操作です。台詞として読まず、続く文章は過ごし方とします。括弧の外は行動、「」は台詞、（）は本人の内心。指定がなければ自然に過ごし、重要な選択は代行しません。過去の時間指定は実行済みです。
経過中の主な変化を時系列で短く描き、穏やかな期間はまとめ、最後の場面に繋げます。施行時刻をまたぐ規則・別行動・予約を実際に経過した分だけ扱い、状況と設定も更新します。途中で本人の判断が必要ならその最初の場面で止め、結末やその後を先取りしません。止めた場面が予約ならhappenedのstopをtrueに、それ以外なら【記録】直下のpauseに今回の本文から立ち止まる箇所を160字以内でそのまま引用します。
"#);
    if let Some(end) = cue.target {
        instructions.push_str(&format!("今回の開始は{at}、希望日時は{end}。途中で判断が必要な場合だけ手前で止め、通常は末尾atを必ず{end}に一致させます。決して超えません。\n"));
        Ok(Some(AdvanceTarget::At(end)))
    } else if cue.condition.is_some() {
        instructions.push_str(r#"今回は日時を指定せず、入力先頭の【…まで】で表す出来事を待ちます。これは希望であり、発生や成功を保証する事実ではありません。確定した予定時刻を優先し、未定なら距離・目的・別行動の経過や障害から自然な所要時間を見積もります。主人公がその出来事に気づいて応じられる最初の瞬間で止めます。条件が満たされそうになければ無理に実現せず、自然な区切りで待ち続けるか選べるようにし、裏事情は明かしません。途中の割り込みも含め必ずpauseの本文引用かhappenedのstop:trueを記録します。
"#);
        Ok(Some(AdvanceTarget::Event))
    } else {
        Err(StoryError::TimelineMismatch)
    }
}
