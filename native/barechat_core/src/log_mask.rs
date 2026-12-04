// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Masking of secrets in log lines before they are stored in the live log ring.

/// Longest line (in chars) the ring keeps.
pub(crate) const LOG_LINE_MAX_CHARS: usize = 2000;

const KEYS: [&str; 5] = ["access_token", "refresh_token", "password", "recovery_key", "secret"];

fn is_tok(c: char) -> bool {
    c.is_ascii_alphanumeric() || matches!(c, '+' | '/' | '=' | '_' | '-')
}

fn starts_ci(chars: &[char], i: usize, word: &str) -> bool {
    let w: Vec<char> = word.chars().collect();
    i + w.len() <= chars.len() && (0..w.len()).all(|k| chars[i + k].to_ascii_lowercase() == w[k])
}

/// Pass 1: `key=value` / `key: "value"`, `Bearer tok`, `Authorization: ...`.
fn mask_keyed(chars: &[char]) -> Vec<char> {
    let n = chars.len();
    let mut out: Vec<char> = Vec::with_capacity(n);
    let mut i = 0;
    'outer: while i < n {
        if starts_ci(chars, i, "authorization") {
            let mut j = i + "authorization".len();
            while j < n && matches!(chars[j], ' ' | '"' | '\'') {
                j += 1;
            }
            if j < n && chars[j] == ':' {
                j += 1;
                while j < n && chars[j] == ' ' {
                    j += 1;
                }
                let mut e = j;
                while e < n && chars[e] != '\n' {
                    e += 1;
                }
                if e > j {
                    out.extend(&chars[i..j]);
                    out.extend("***".chars());
                    i = e;
                    continue 'outer;
                }
            }
        }
        if starts_ci(chars, i, "bearer") && i + 6 < n && chars[i + 6] == ' ' {
            let mut j = i + 7;
            while j < n && chars[j] == ' ' {
                j += 1;
            }
            let mut e = j;
            while e < n && !chars[e].is_whitespace() && !matches!(chars[e], '"' | '\'') {
                e += 1;
            }
            if e > j {
                out.extend("Bearer ***".chars());
                i = e;
                continue 'outer;
            }
        }
        for key in KEYS {
            if starts_ci(chars, i, key) {
                let mut j = i + key.len();
                while j < n && matches!(chars[j], ' ' | '"' | '\'') {
                    j += 1;
                }
                if j < n && matches!(chars[j], '=' | ':') {
                    j += 1;
                    while j < n && matches!(chars[j], ' ' | '"' | '\'') {
                        j += 1;
                    }
                    let mut e = j;
                    while e < n
                        && !chars[e].is_whitespace()
                        && !matches!(chars[e], '"' | '\'' | ',' | ';' | '&' | ')' | '}' | ']')
                    {
                        e += 1;
                    }
                    if e > j {
                        out.extend(&chars[i..j]);
                        out.extend("***".chars());
                        i = e;
                        continue 'outer;
                    }
                }
            }
        }
        out.push(chars[i]);
        i += 1;
    }
    out
}

/// Pass 2: Matrix user ids `@local:server[:port]`.
fn mask_user_ids(chars: &[char]) -> Vec<char> {
    let n = chars.len();
    let mut out = Vec::with_capacity(n);
    let mut i = 0;
    while i < n {
        if chars[i] == '@' {
            let mut j = i + 1;
            while j < n && !chars[j].is_whitespace() && !matches!(chars[j], ':' | '@') {
                j += 1;
            }
            if j > i + 1 && j < n && chars[j] == ':' {
                let mut e = j + 1;
                while e < n && (chars[e].is_ascii_alphanumeric() || matches!(chars[e], '.' | '-')) {
                    e += 1;
                }
                if e > j + 1 {
                    if e + 1 < n && chars[e] == ':' && chars[e + 1].is_ascii_digit() {
                        e += 1;
                        while e < n && chars[e].is_ascii_digit() {
                            e += 1;
                        }
                    }
                    out.extend("@***:***".chars());
                    i = e;
                    continue;
                }
            }
        }
        out.push(chars[i]);
        i += 1;
    }
    out
}

/// Pass 3: known token prefixes and long opaque runs. A run right after `$`
/// is an event id and is kept.
fn mask_tokens(chars: &[char]) -> Vec<char> {
    let n = chars.len();
    let mut out = Vec::with_capacity(n);
    let mut i = 0;
    while i < n {
        if !is_tok(chars[i]) {
            out.push(chars[i]);
            i += 1;
            continue;
        }
        let mut e = i;
        while e < n && is_tok(chars[e]) {
            e += 1;
        }
        let run = &chars[i..e];
        let event_id = i > 0 && chars[i - 1] == '$';
        let prefixed = ["syt_", "mct_", "mrt_"].iter().any(|p| starts_ci(chars, i, p));
        if prefixed || (!event_id && run.len() >= 40) {
            out.extend("***".chars());
        } else {
            out.extend(run);
        }
        i = e;
    }
    out
}

/// purpose: replace credentials in one log line with `***` and cap its length.
/// Masked: Matrix user ids, access/refresh tokens, passwords, recovery keys,
/// secrets, Bearer / Authorization values, `syt_`/`mct_`/`mrt_` tokens and
/// opaque runs of 40+ token characters. NOT masked: room ids (`!x:y`) and
/// event ids (`$x`) - they are not credentials and are needed for debugging.
/// Idempotent.
pub(crate) fn mask_log_line(line: &str) -> String {
    // Cap first to bound the work, then again since masking can only shrink
    // most text but never be trusted to.
    let chars: Vec<char> = line.chars().take(LOG_LINE_MAX_CHARS).collect();
    let chars = mask_keyed(&chars);
    let chars = mask_user_ids(&chars);
    let chars = mask_tokens(&chars);
    chars.into_iter().take(LOG_LINE_MAX_CHARS).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn masks_each_secret_shape() {
        let m = mask_log_line("login ok access_token=syt_abc123 user @alice:example.org");
        assert!(m.starts_with("login ok"), "{m}");
        assert!(!m.contains("syt_abc123") && !m.contains("alice") && !m.contains("example.org"), "{m}");
        let m = mask_log_line("Authorization: Bearer eyJ.abc.def");
        assert!(!m.contains("eyJ.abc.def"), "{m}");
        let m = mask_log_line("password: \"hunter2\" next");
        assert!(!m.contains("hunter2") && m.contains("next"), "{m}");
        let m = mask_log_line("Refresh_Token = \"abc\" and mrt_zzz and Bearer qqq");
        assert!(!m.contains("abc") && !m.contains("mrt_zzz") && !m.contains("qqq"), "{m}");
        let long = "A".repeat(45);
        assert!(!mask_log_line(&format!("key {long} end")).contains(&long));
    }

    #[test]
    fn room_and_event_ids_kept() {
        let ev = format!("${}", "a1B2".repeat(11));
        let s = format!("in !room123:example.org event {ev}");
        assert_eq!(mask_log_line(&s), s);
    }

    #[test]
    fn idempotent() {
        let once = mask_log_line("x password=hunter2 @bob:srv.org:8448 Authorization: Bearer t");
        assert_eq!(mask_log_line(&once), once);
    }

    #[test]
    fn multibyte_near_cap_does_not_panic() {
        for unit in ["я", "😀", "é@я:х"] {
            for n in [1990usize, 1999, 2000, 2001, 2500] {
                let s = unit.repeat(n);
                let m = mask_log_line(&s);
                assert!(m.chars().count() <= LOG_LINE_MAX_CHARS);
            }
        }
        let s = format!("{}password=секрет", "я".repeat(1995));
        let _ = mask_log_line(&s);
    }
}
