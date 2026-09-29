#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Canon p.6: the last step before the owner pushes is a machine check, not a
# re-read. The one that decides is the pre-push hook: it refuses a push whose
# history carries hub task numbers, node names or host addresses. Its verdict
# only exists at push time and its pattern list lives in the hook, so the owner
# currently has to push blind and read the refusal afterwards -- at which point
# the branch is already on the node.
#
# This prints that verdict BEFORE the push, and pushes nothing itself.
#
#   tool/release/owner_push_check.sh
#
# Exit codes, deliberately distinct so a wrapper can tell them apart:
#   0  delta is clean  -> the last line is the push command, for the owner
#   1  privacy hits    -> the matches are printed, push would be REFUSED
#   2  cannot verify   -> no patterns, no remote, or no local base to compare
#
# 2 is the important one. A checker that cannot reach its patterns must not
# report "clean": the honest answer is "I did not look", not "nothing found".
#
# Pattern resolution, in order:
#   1. environment PRIV_MSG + PRIV_DIFF (both, or neither)
#   2. the PRIV variable of the pre-push hook
#        path: $PRIV_HOOK, else <git-common-dir>/hooks/pre-push
#   3. neither -> exit 2, loudly
# The patterns are read at runtime and never written into this file: a literal
# copy here would be a copy of the very list the check is meant to keep out of
# the repository.
#
# The github remote is resolved by URL, not by name: it is spelled `origin`
# today and will be `github` after the rename, and a script hardcoded to either
# name goes quiet on the day it is wrong.

set -u

die() {
	printf '%s\n' "$@" >&2
	exit 2
}

say() {
	printf '%s\n' "$*"
}

# ---------------------------------------------------------------- parameters

msg_pattern=""
diff_pattern=""
pattern_source=""

if [ -n "${PRIV_MSG:-}" ] || [ -n "${PRIV_DIFF:-}" ]; then
	# Half a configuration is a typo, not a shorter list.
	[ -n "${PRIV_MSG:-}" ] && [ -n "${PRIV_DIFF:-}" ] ||
		die "PRIV_MSG и PRIV_DIFF надо оба или ни одного — получено только одно." \
			"Это остановка проверки (exit 2), а не чистый результат."
	msg_pattern="$PRIV_MSG"
	diff_pattern="$PRIV_DIFF"
	pattern_source="окружение PRIV_MSG / PRIV_DIFF"
else
	common_dir="$(git rev-parse --git-common-dir 2>/dev/null || true)"
	hook_path="${PRIV_HOOK:-${common_dir:+$common_dir/}hooks/pre-push}"

	[ -f "$hook_path" ] && [ -r "$hook_path" ] ||
		die "Не читается хук приватности: $hook_path" \
			"Он и есть источник паттернов; без него скрипт не знает, что искать." \
			"Укажи путь в PRIV_HOOK или задай PRIV_MSG и PRIV_DIFF. Это exit 2, НЕ «чисто»."

	hook_priv="$(sed -n "s/^PRIV='\(.*\)'\$/\1/p" "$hook_path" | head -1)"
	[ -n "$hook_priv" ] ||
		die "В $hook_path нет строки вида PRIV='...' — источник паттернов изменился." \
			"Скрипт не станет гадать: это exit 2, НЕ «чисто»."

	msg_pattern="$hook_priv"
	diff_pattern="$hook_priv"
	pattern_source="хук приватности (переменная PRIV): $hook_path"
fi

# -------------------------------------------------------------------- remote

remote_line="$(git remote -v 2>/dev/null | grep ' (push)' | grep -i github || true)"

if [ -z "$remote_line" ]; then
	say "Не нашёл remote, чей push-URL содержит 'github'."
	say "Имеющиеся remote:"
	git remote -v 2>/dev/null | sed 's/^/  /'
	die "Без него нечего проверять перед отправкой — это exit 2, НЕ «чисто»."
fi

remote_count="$(printf '%s\n' "$remote_line" | wc -l | tr -d ' ')"
if [ "$remote_count" -ne 1 ]; then
	printf '%s\n' "$remote_line" | sed 's/^/  /'
	die "Под github подходят $remote_count remote — не угадываю, какой." \
		"Переопредели базу через PUSH_CHECK_BASE_REF."
fi

remote="$(printf '%s\n' "$remote_line" | awk '{print $1}')"

# --------------------------------------------------------------------- refs

base_branch="$(git config fleet.base 2>/dev/null || echo main)"
base_ref="${PUSH_CHECK_BASE_REF:-$remote/$base_branch}"
head_ref="${PUSH_CHECK_HEAD_REF:-main}"

git rev-parse --verify --quiet "$base_ref^{commit}" >/dev/null ||
	die "Нет локальной копии удалённой базы: $base_ref" \
		"Обнови её и повтори (fetch). Проверять нечего — это exit 2, НЕ «чисто»."
git rev-parse --verify --quiet "$head_ref^{commit}" >/dev/null ||
	die "Нет локальной ветки: $head_ref — это exit 2, НЕ «чисто»."

# A rewritten history would make the three-dot diff below compare against a
# merge base that is not what would be pushed, and the summary would then be a
# description of something nobody is about to send.
git merge-base --is-ancestor "$base_ref" "$head_ref" 2>/dev/null ||
	die "$head_ref не стоит на $base_ref — база переписана." \
		"Дельта в этом случае не описала бы то, что уедет на сервер (exit 2)."

count="$(git rev-list --count "$base_ref..$head_ref")"

# -------------------------------------------------------------------- report

say "=== ДЕЛЬТА $base_ref..$head_ref ==="
say "remote:            $remote  (по URL, имя может смениться)"
say "база:              $base_ref"
say "ветка:             $head_ref"
say "паттерны:          $pattern_source"
say "коммитов в дельте:  $count"
say ""

if [ "$count" -eq 0 ]; then
	say "Дельта пуста — отправлять нечего, команда push не выводится."
	exit 0
fi

say "--- сабжекты ---"
git log --format='  %h %s' "$base_ref..$head_ref"
say ""

say "--- diff --stat ---"
git diff --stat "$base_ref...$head_ref" | sed 's/^/  /'
say ""

# ------------------------------------------------------------- privacy sweep
# Same two surfaces the hook reads, in the same order, so a clean verdict here
# predicts the hook's verdict rather than approximating it.

msg_hits_total="$(git log --format=%B "$base_ref..$head_ref" | grep -cE "$msg_pattern" || true)"
diff_hits_total="$(git diff "$base_ref...$head_ref" | grep -E '^\+' | grep -cE "$diff_pattern" || true)"

msg_hits="$(git log --format=%B "$base_ref..$head_ref" | grep -nE "$msg_pattern" | head -5 || true)"
diff_hits="$(git diff "$base_ref...$head_ref" | grep -E '^\+' | grep -nE "$diff_pattern" | head -5 || true)"

# A pattern grep rejects as a bad ERE prints no count. That would reach the
# comparison below as an empty string, compare as false and be printed as
# "clean" -- the one lie this script must never tell.
for _count in "$msg_hits_total" "$diff_hits_total"; do
	case "$_count" in
	'' | *[!0-9]*)
		die "грeп не отдал счётчик ('$_count') — паттерн не парсится как ERE." \
			"Это exit 2, НЕ «чисто»: проверка не состоялась."
		;;
	esac
done

say "--- приватность ---"
say "грeп 1, тексты коммитов:  $msg_hits_total совпадений"
say "грeп 2, добавленные строки (+): $diff_hits_total совпадений"
say ""

if [ "$msg_hits_total" -gt 0 ] || [ "$diff_hits_total" -gt 0 ]; then
	[ "$msg_hits_total" -gt 0 ] && {
		say "грeп 1 — тексты коммитов:"
		printf '%s\n' "$msg_hits" | sed 's/^/  /'
		[ "$msg_hits_total" -gt 5 ] && say "  ... всего $msg_hits_total, показаны первые 5"
	}
	[ "$diff_hits_total" -gt 0 ] && {
		say "грeп 2 — добавленные строки:"
		printf '%s\n' "$diff_hits" | sed 's/^/  /'
		[ "$diff_hits_total" -gt 5 ] && say "  ... всего $diff_hits_total, показаны первые 5"
	}
	say ""
	say "ВЕРДИКТ: ГРЯЗНО. Push с этой дельтой хук приватности НЕ пропустит."
	say "Ничего не отправлено — этот скрипт не пушит. (exit 1)"
	exit 1
fi

say "ВЕРДИКТ: ЧИСТО — ни тексты коммитов, ни добавленные строки не сматчились."
say ""
say "ГОТОВО К ОТПРАВКЕ, команда для владельца:"
say "  git push $remote $head_ref"
exit 0
