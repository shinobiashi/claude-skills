---
name: review-loop
description: >
  重大度ベースの終了条件を持つ収束型コードレビューループを実行するスキル。
  「レビューして」「review-loop」「再レビュー」「レビューを回して」「マージ前チェック」
  など、コードレビュー・再レビュー・レビューの収束確認を求められたら必ずこのスキルを使う。
  指摘ゼロではなく「R1指摘(Critical/High/Medium)の全解消 かつ 新規Critical/Highゼロ」を
  APPROVE 条件とし、最大3ラウンドで必ず終了する。
  ラウンド管理・指摘ID採番・ベースライン除外・バックログ振り分けを自動で行う。
  リポジトリの CLAUDE.md にある「絶対に守るルール」をレビュー観点の第一級項目として扱う。
---

# review-loop — 収束型コードレビューループ

「指摘ゼロ」を目指さない。**R1 の Critical/High/Medium 指摘がすべて解消し、かつ新規の
Critical/High がゼロになったら APPROVE で終了**するレビューループを、最大3ラウンドで実行する
(R2/R3 の正確な条件は各章を参照)。

## プロジェクト設定の読み取り

起動時にリポジトリ直下の `CLAUDE.md` を読み、以下を決める。記載が無い項目は既定値を使う。

| 項目 | CLAUDE.md から読む内容 | 既定値 |
|---|---|---|
| 品質チェック | lint / 静的解析 / テスト / ビルドのコマンド一式 | `composer lint` → `composer analyze` → `composer test` → `npm run build`(`composer.json` / `package.json` の scripts に存在するものだけ) |
| 絶対ルール | 「絶対に守るルール」「設計上の不変条件」「やってはいけないこと」等の節 | CLAUDE.md の禁止事項全般 |
| レビュー基準 | `docs/review-criteria.md`(重大度定義・絶対ルール直行チェックリスト・指摘の記法) | 本スキルの「重大度定義」章 |
| 設計ドキュメント | `docs/ARCHITECTURE.md`、`docs/ADR/`、`docs/DESIGN.md` 等 | CLAUDE.md 本文 |
| ベースブランチ | PR のベースブランチ | `main` |
| 記録の置き場所 | `R*.md`・baseline・backlog を置く場所、またはリポジトリに置かない旨 | `dev-cycle` から渡されればそれ。無ければ `docs/` があれば `docs/reviews/<ブランチ>/`(baseline・backlog は `docs/` 直下)、`docs/` が無ければ `$(git rev-parse --path-format=absolute --git-common-dir)/dev-cycle/<ブランチ>/`(backlog も同じ場所。baseline は許容済みの項目をブランチをまたいで使うので `$(git rev-parse --path-format=absolute --git-common-dir)/dev-cycle/review-baseline.md`) |

以下、「品質チェック」はこの表のコマンド一式を順に実行し、すべて成功することを指す。
本文の `docs/reviews/<ブランチ名>/`・`docs/review-baseline.md`・`docs/review-backlog.md` は、記録の置き場所が別のときはそこに読み替える。
`docs/` の無いリポジトリに、記録のためだけに `docs/` を作らない(スキル集・個人用ツールでは不要な変更になる)。`.git/` の下は
追跡されずセッションをまたいで残るので、ラウンドの自動判定もそのまま働く(linked worktree では `.git` がファイルなので、場所は必ず
`git rev-parse --path-format=absolute --git-common-dir` で解決する)。Codex・Copilot はそこを読めないので、backlog に送った指摘は
PR 本文に並べる(`dev-cycle` は Step 4 で書く。`start-task` で PR を作るときは、本文に「今回は直さない指摘」の節を足す)。

## 前提: commit / push の扱い

グローバル CLAUDE.md の運用方針により、commit / push は**現在のセッションでユーザーが明示的に
指示した場合のみ**行う。review-loop の起動自体は commit/push の指示とはみなさない。

- **許可されている場合**(`dev-cycle` から起動されて commit が許可されている、またはユーザーが
  このセッションで「commit してよい」「push してよい」と明示した場合):
  - **各ラウンドの修正が完了し品質チェックが green になった時点で commit してよい**。
    コミットメッセージは Conventional Commits・英語、対応する指摘ID(R1-x等)を本文に含める
  - **push してよい**のは、許可の範囲内かつそのブランチの作業として妥当な範囲の場合のみ。ただし以下は
    **必ず作業前にユーザーに確認する**(判断に迷う=確認、が原則):
    - 現在のブランチが `main`(またはベースブランチ)である場合(review-loop の対象は常にコード差分
      なので、main 上では必ず確認する)
    - リモートに存在しないブランチを新規に push する(初回 push でリモートブランチを作る)場合
    - force push が必要になる状況(履歴の乖離・rebase 後など)
    - 1つの論理変更として commit すべきか、複数コミットに分割すべきか判断が割れる場合
    - 品質チェックが red のまま次のラウンドに進まざるを得ない、または
      どうしても green にできない場合(まず自力で解決を試み、それでも無理なら確認)
    - レビューで見つけた修正が絶対ルールに関わる、または main にマージ済みの DB スキーマ・
      マイグレーションの編集を含むなど、影響範囲が大きく後戻りしにくい場合
    - その他、コミット/プッシュしてよいか一般的に見て判断に迷うケース全般
  - 上記に該当しない通常の commit/push は都度確認を挟まず進めてよいが、各ラウンド完了時に
    「何を commit/push したか」を必ずユーザーに報告する
- **許可されていない場合**: 各ラウンドの修正は作業ツリーに残したまま、ラウンドの結果を報告して
  AskUserQuestion で「commit する / commit せずに次ラウンドへ / ここで中断」を確認する。
  commit せずに進んでも、次ラウンドの差分対象は `snapshot.sh diff R<n>`(下記「ラウンドの対象を記録する」)で
  前ラウンドの修正だけを取れる。R<n>.md の `修正後HEAD` には `<sha>(+ 未コミット差分)` と記す
- レビュー・説明は日本語、コード・コミットメッセージは英語
- 不要なファイル変更をしない(レビューで見つけた指摘の修正範囲を超えて触らない)

## 全体フロー

```
R1: フルレビュー → Critical/High/Medium を修正 → 品質チェック green → commit(許可時。必要なら push)
R2: R1修正差分のみ再レビュー(検証モード) → R1指摘の解消判定
    → 未解消のR1指摘・新規Critical/Highを修正(新規Mediumは可能なら修正) → commit(許可時。必要なら push)
R3: (R2でR1指摘が未解消 or 新規Critical/Highが残った場合のみ) 修正 → 最終判定 → commit(許可時。必要なら push)
その後: PR作成は start-task スキル(または dev-cycle)に委譲
       → Copilot / Codex を独立最終ゲートとして実行(本スキルの範囲外、fix-copilot-review スキル)
```

- Low・差分範囲外の指摘は**修正せず** `docs/review-backlog.md` へ追記する
- `docs/review-baseline.md` に記載済みの許容項目は**指摘しない**
- R3 終了時点で Critical/High が残る場合のみ、ユーザーに判断を委ねる(無限ループ禁止)

## ラウンドの自動判定

レビュー結果は `docs/reviews/<ブランチ名>/R<n>.md` に保存する。
スキル起動時に以下でラウンドを決定する:

1. `git branch --show-current` でブランチ名を取得(`main` 上で呼ばれた場合は
   対象ブランチをユーザーに確認する)
2. `docs/reviews/<ブランチ名>/` 内の既存 `R*.md` を確認
   - 無ければ **R1**
   - `R1.md` のみあれば **R2**
   - `R2.md` があれば、その**判定**を読んで分岐する:
     - 判定が **APPROVE** → ループは R2 で完了済み。R3 として再実行せず、ユーザーに
       「ループは完了しています(R2でAPPROVE済み)。新規ループを始めるなら reset を
       指示してください」と伝える
     - 判定が **CHANGES REQUESTED** → **R3**
   - `R3.md` まで存在する場合はループ完了済み。再実行せず、ユーザーに
     「ループは完了しています。新規ループを始めるなら reset を指示してください」と伝える
3. ユーザーが「reset」「最初から」と言った場合はディレクトリ内の `R*.md` を
   アーカイブ(`archive/` へ移動)し、`snapshot.sh clean` でスナップショットも消して R1 から開始

### ラウンドの対象を記録する（`scripts/snapshot.sh`）

各ラウンドは、**レビューを始める前に**対象をスナップショットとして記録し、表示された sha を R<n>.md の冒頭に書く。
R2 以降の差分起点は前ラウンドのスナップショットとする。HEAD ではなく作業ツリーを記録するのは、未コミット差分で
ループを始めたり commit せずに次ラウンドへ進んだりすると、レビュー対象と修正が同じ作業ツリーに混ざり、HEAD からは
「前ラウンドの修正だけ」を取り出せなくなるため。未追跡の新規ファイルはどの `git diff` にも出ない
(実績: paidy-wc PR #40。R1 を未コミット差分 + 新規の未追跡スクリプトで始めたため、R2 で修正前の状態を保存しておいた
patch から作り直すことになり、その途中で `git archive` が `export-ignore` の `.claude/`・`docs/` を黙って落とした)。

```bash
S=<Base directory for this skill>/scripts/snapshot.sh

"$S" save R1               # レビュー開始前に。未コミット差分・未追跡ファイル込みの作業ツリーを記録し sha を出す
"$S" diff R1               # R1 の対象 → 現在の作業ツリー(= R1 の修正だけ。commit したかどうかは問わない)
"$S" diff R1 R2 --stat     # 保存済みの 2 ラウンド間。git diff のオプションはそのまま渡せる
"$S" diff R1 R2 -- docs/   # パスで絞る(`--` の後ろ。パスはリポジトリのルートから)
"$S" list                  # このブランチのスナップショット
"$S" clean                 # このブランチのスナップショットを消す(ループ終了時・reset 時)
```

- HEAD・index(stage 済みの内容)・ブランチ・ファイルは変えない。スナップショットは作業ツリーを tree に、HEAD を親にした
  コミットで、`refs/review-loop/<branch>/R<n>` が保持する(通常の `git push` では送られない)。作業ツリーが clean なら
  HEAD そのものを記録する。`.gitignore` 対象のファイルは入らない
- `bash scripts/test-snapshot.sh "$PWD/scripts/snapshot.sh"` でシナリオテスト(35 件)が走る(引数は絶対パス)

## 重大度定義(全ラウンド共通・全ツール共通)

`docs/review-criteria.md` がある場合は、重大度定義・絶対ルール直行チェックリスト・指摘の記法を
そこに一本化している(Claude Code / Codex / GitHub Copilot 共通)ので、**このスキルでレビューする
前に必ず読み、そちらを優先する**。無い場合は以下の定義を使う:

| 重大度 | 定義 |
|---|---|
| **Critical** | セキュリティ脆弱性(SQLi / XSS / CSRF / nonce欠落 / capability チェック漏れ / エスケープ漏れ)、データ破壊・損失、認証バイパス |
| **High** | 明確なバグ、仕様違反、CLAUDE.md の絶対ルール違反、WordPress/WooCommerce のフック契約違反、HPOS 非互換、後方互換の破壊、致命的な型エラー |
| **Medium** | パフォーマンス懸念(N+1、無限 autoload、キャッシュ欠落)、エラーハンドリング不足、テスト欠落 |
| **Low** | 命名、コメント、リファクタ提案、スタイル、WPCS の軽微な逸脱 |

判定に迷ったら低い方に倒す(重大度インフレを防ぐ)。

**絶対ルール直行チェックリスト**: CLAUDE.md の絶対ルール(「プロジェクト設定の読み取り」参照)を
レビュー観点の第一級項目として扱う。R1 の最初に、各ルールを差分に照らして1件ずつ確認する
(`docs/review-criteria.md` にチェックリストがあればそれを使う)。絶対ルールに反する差分は、
理由を問わず **High 以上**として扱う。

## R1: フルレビュー

対象: ベースブランチからの差分すべて(commit 済みの変更に加え、作業ツリーの未コミット差分と未追跡ファイルも含む)。
`snapshot.sh save R1` で記録してから `git diff <base>...refs/review-loop/<branch>/R1` で取る(ベースブランチが `main` と
異なる場合はユーザーに確認)。`git diff <base>...HEAD` だけでは未コミット・未追跡の変更が漏れる。

手順:
1. `docs/review-baseline.md` を読む(無ければ後述のテンプレートで作成)
2. 絶対ルール直行チェックリストを差分に照らして確認する
3. 差分をレビューし、以下のフォーマットで `docs/reviews/<ブランチ>/R1.md` に出力する
   - **独立サブエージェントを併用する**: 自分（実装者）のレビューは自分の設計判断の盲点を再現しやすい。
     上の R1 の差分をファイルに書き出し、フレッシュコンテキストのサブエージェント
     (`general-purpose`。可能なら上位モデル)に CLAUDE.md・baseline・backlog を読ませたうえで
     敵対的レビューをさせ、その結果を自分の指摘とマージしてから R1.md に書く(実績: 自己レビューが
     High 2 件のところ、サブエージェントが別の High 2 件・Medium 2 件を検出)。サブエージェントの
     重大度も鵜呑みにせず、実ソースや実測で裏取りしてから採用する
4. 差分範囲**外**の既存コードへの指摘は「対象外指摘」セクションに分離する
5. Critical/High が1件も無ければ冒頭に **APPROVE** と明記する

出力フォーマット:

```markdown
# R1 レビュー結果
- 対象: <base>...<R1 スナップショット sha>(HEAD <sha> + 未コミット差分 / 未コミット差分なし)
- 判定: APPROVE / CHANGES REQUESTED

## 指摘
### [R1-1][Critical][src/Services/Example.php:42]
内容の説明(1〜3行)
**修正方針:** 1行で

### [R1-2][High][src/js/Example.tsx:118]
...

## 対象外指摘(差分範囲外)
- [R1-X1][Medium][...] ...

## Low(backlogへ)
- [R1-L1][Low][...] ...
```

6. レビュー後、**Critical/High/Medium をすべて修正**する
7. Low と対象外指摘は `docs/review-backlog.md` に追記する(修正しない)
8. 修正完了後、品質チェックを実行する(green にならない場合は
   Critical/High 相当として扱い追加修正し、それでも green にできなければユーザーに確認する)
9. green になったら「前提」章に従って commit する(対応した指摘ID R1-x をメッセージ本文に含める、
   Conventional Commits・英語)。push するかどうかも「前提」章の確認基準に従う
10. R1.md 末尾に `修正後HEAD: <sha>` として追記する

## R2: 検証再レビュー

対象: R1 の修正で変更された差分のみ。開始時に `snapshot.sh save R2` で記録し、`snapshot.sh diff R1 R2` で取る
(R1 の修正を commit したか作業ツリーに残したままかに関係なく、同じ差分になる)。

これは**自由探索ではなく検証タスク**である:

1. R1.md を読み、Critical/High/Medium の各指摘IDについて
   **解消 / 未解消** を1件ずつ判定する(R1 と同様に独立サブエージェントへ「R1.md + 修正差分」を渡して
   検証させ、自分の判定と突き合わせる)
   - **解消がテストの追加・書き換えに依存する指摘**(「テストが無い」「テストがトートロジー」等)は、コードを
     読むだけで「解消」と判定しない。**対象の分岐・ガードを一時的に壊し、そのテストが落ちること**(ミューテーション)を
     実測する。確認後は必ず元に戻し、`git diff --stat` が空(または実測前と一致)であることを確認する
     (`git stash`/`checkout` で戻さない。未コミット差分を巻き込むため)。テストコマンドは CLAUDE.md の品質チェックに従う
     (実績: PR #61 で R1-1「トートロジーのテスト」の解消を、分岐に 1 行足して当該テストが失敗することで確認できた)。
     独立サブエージェントに検証を渡す場合は、この手順と「実測後に元へ戻す」ことをプロンプトで明示する
   - **この手順は手書きせず、同梱の `scripts/mutate-check.sh` を使う**(次節。何個もまとめて試すときは `scripts/mutate-batch.py`)。
     作業ツリーではなくコミットを読む検査(`git archive` で作る配布 ZIP など)には `scripts/mutate-commit-check.sh` を使う
2. R1 の修正によって**新たに混入した**問題のみ、新規指摘として [R2-連番] で報告する
   (新規 Medium が見つかった場合、その場で簡単に直せるなら修正してよい。無理に修正せず
   backlog へ送ってもよい。いずれも収束判定には影響しない — 影響するのは新規 Critical/High のみ)
3. 禁止事項:
   - R1 で指摘済み・許容済み・backlog 送りにした項目を別の表現で再指摘しない
   - 差分起点より前から存在するコードへの新規指摘をしない(見つけたら backlog へ)
4. **APPROVE 条件(両方を満たす場合のみ)**:
   a. R1 の Critical/High/Medium が**すべて解消**している(1件でも未解消なら
      APPROVE 不可。未解消のものは新しい ID を振らず、元の R1-x のまま修正する
      — 「新規指摘ではないので新規Critical/Highのみ修正」というR2の制約の対象外)
   b. 新規に混入した Critical/High が**ゼロ**である
   両方満たせば冒頭に **APPROVE** → **ループ終了**(この回に修正があれば「前提」章に従って commit する)
5. a・bのいずれかが未達なら、未解消のR1指摘の修正 および/または 新規 Critical/High の
   修正を行い、品質チェックを再実行、green なら「前提」章に従って commit して
   (push は確認基準に従う)R3 へ

出力は R1 と同フォーマットで `R2.md` に保存。冒頭に R1 指摘の解消判定表を付ける:

```markdown
## R1 指摘の解消判定
| ID | 重大度 | 判定 |
|---|---|---|
| R1-1 | Critical | 解消 |
| R1-2 | High | 未解消 → 下記 R2-1 参照 |
```

## ミューテーション検証（`scripts/mutate-check.sh`）

ガードを1つ壊し、それを固定しているはずのテストを走らせ、**どう終わってもファイルを元に戻す**。
答えるのは「テストは気づいたか」の一点だけ。

```bash
M=<Base directory for this skill>/scripts/mutate-check.sh

# 行を消す（最頻出）
"$M" --file includes/class-foo.php \
     --delete-matching "search_columns.*post_title" \
     --expect 'test_search_matches_titles_only' \
     --test-cmd 'composer test -- --filter Test_Foo'

# 文字列を差し替える / 複数行のブロックを差し替える
"$M" --file includes/class-foo.php --replace "'read_post'" "'exist'" ...
"$M" --file includes/class-foo.php --replace-file old.txt new.txt ...

# JS（Vitest / Jest）: --expect はテスト名（describe を除いた it の文言）の一部でよい
"$M" --file assets/src/Foo.tsx --replace "keyCode !== 229" "true" \
     --expect 'IME conversion' \
     --test-cmd 'npx vitest run assets/src/Foo.test.tsx'

# 変異の内容だけ確認して戻す（テストは走らせない）
"$M" --file includes/class-foo.php --delete-matching '...' --dry-run

# 厳密モード: 落ちたテストがすべて --expect に一致した時だけ CAUGHT
"$M" --file includes/class-foo.php --delete-matching '...' --only \
     --expect 'test_a|test_b' --test-cmd '...'

# まだコミットしていない修正を試す（「前提」章で commit が許可されていない R2、dev-cycle の確認ゲート前）
"$M" --file includes/class-foo.php --allow-dirty --delete-matching '...' --expect '...' --test-cmd '...'
```

`--expect` が照合する「失敗の見出し」は、既定で PHPUnit（`1) Class::test`）・Vitest（`× name` /
`FAIL  file > suite > name`）・Jest（`✕ name` / `● Suite › name`）・Playwright（`1) [chromium] › a.spec.ts:3:5 › describe › name`。
`list`・`line` レポーターの失敗の見出しで、PHPUnit と同じ形として当たる。`--expect` はテスト名の一部でよい）。Jest がファイルごとに出す `FAIL <パス>` 行はテスト名を含まないので数えない
（以前は数えていたため、狙ったテストだけが落ちても `--only` が「NOT CAUGHT CLEANLY」と誤判定した）。それ以外のランナーは `--failure-line <ERE>` で渡す。
テストの出力に NUL のバイトがあっても、失敗の見出しと BROKEN の行は行として読む（`grep -a` の後に NUL を落とす。以前は grep が出力をバイナリとみなして
`Binary file … matches` だけを返し〔GNU grep 3.5 以降は何も返さない〕、捕まえた変異が NOT CAUGHT BY THE NAMED TEST になり、壊れた実行が BROKEN にならなかった。issue #44）。
照合の前に、出力から端末のエスケープ（CSI。色とカーソルの移動）を取り除き、`--- failing tests ---` の一覧と BROKEN の引用にも取り除いた後の行を出す。
以前は、見出しがエスケープで始まると行頭の `^[[:space:]]*` に当たらなかった。そのため、名指したテストが落ちていても NOT CAUGHT BY THE NAMED TEST になり、一覧も出なかった。
Playwright の `line` レポーターは、出力が端末でなくても失敗の前に `ESC[1A ESC[2K` を書く。`FORCE_COLOR` で色を付けると、`list` レポーターでも見出しが色のエスケープで始まる（issue #66。1.59.1 で確認）。
続けて、UTF-8 でないバイトを U+FFFD（`�`）に置き換える。以前は、macOS の UTF-8 のロケールで、一致する箇所より前にそのバイトがある行を `grep` が見落とし、
壊れた実行が BROKEN でなく CAUGHT になり、名指したテストも外れた（issue #76）。`--expect` は呼び出し側のロケールのまま照合する（`.` は日本語の 1 文字にも当たる）。
出力は UTF-8 として読むので、EUC-JP などで書かれた日本語のテスト名には当たらない（ASCII の部分には当たる）。
UTF-8 でないロケール（`LC_ALL=C` など）では、置き換えた後の `�` は 3 バイトなので、`.` 1 つでは当たらない。
取り除き・置き換えに失敗したときは、判定せずに exit 2 で止まる。テストが通ったとき（exit 0）は、出力が無くても決まるので NOT CAUGHT を出す。

終了コード: `0` 捕捉できた（ガードは本当にテストされている） / `1` 捕捉できなかった
（テストが通ってしまった、`--expect` と違うテストが落ちた、変異がコードを壊した〔BROKEN〕、
`--only` で他のテストも落ちた） / `2` セットアップ失敗か、復元の失敗か、落ちたテストの出力を読めなかった（何も判定していない）。
判定を出した後にファイルが変わっていたとき（テストが残したプロセスが書いたなど。中身と、`--allow-dirty` でなければ mode・index も）も、RESTORE FAILED の行を出して exit 2 で終わる（以前は判定の終了コードのままだった。issue #98）。
`--expect`・`--failure-line` が `grep -E` で読めない正規表現なら、控えを取る前・テストを走らせる前に exit 2 で止まる
（以前は `grep` のエラーを「一致なし」と読み、テストを最後まで走らせてから NOT CAUGHT BY THE NAMED TEST と誤って判定した。issue #27）。

**変異がガードではなくコードを壊した時は BROKEN（exit 1）**: 出力に読み込みレベルの破損
（PHP の Parse error・`Class "…" not found`・`Call to undefined function`、JS の SyntaxError・ReferenceError）が
あれば、`--expect` のテストが落ちていても捕捉とは数えない。全テストが同じ理由で落ちるので何も証明しないため
（実績: jp4wc-rakusync P1-S12 で、`use` の無いクラス名に差し替えた変異が 4 件すべてを落とし、CAUGHT と読んだ）。
null の参照や型エラーは、ガードを外して正当に起きるので対象にしない。意図した時だけ `--allow-errors`。
`--expect` 以外のテストも落ちた時は、判定は変えずに WARNING と件数を出す。関連テストが一緒に落ちるのは
普通なので既定では失敗にしないが、`--only` を付けると失敗（NOT CAUGHT CLEANLY）にする。

手書きのループに戻さない理由 — スクリプトが面倒を見る4点:

- **必ず復元する**（`trap` で EXIT/INT/TERM/HUP を捕捉）。共有ワーキングツリーに変異を残す事故を防ぐ。
  控えが取れなければ（取った控えがファイルと一致しなければ）変異を当てずに exit 2 で止まる
  （実績: `-` で始まるパスを `basename`・`cp` がオプションと読み、控えが無いまま変異を当てて元に戻せなかった。issue #26）。
  シグナルで止まったときは、復元の前に `stopped by SIG…; nothing was concluded.` の行を出す。
  - 復元に失敗したときは、RESTORE FAILED の行が最後に来る
  - 以前は `--- running: … ---` の後に何も出さず、`mutate-batch.py` がその行を ERROR の理由にしていた（issue #37）
  - 判定を出し始めてから（`--dry-run` ではファイルを戻してから）届いたシグナルは無視し、判定と終了コードを保つ。以前は判定の後に「nothing was concluded」と出して exit 2 で終わっていた（issue #40）
  - 起動時に無視されていたシグナル（`nohup` の SIGHUP、スクリプトの中で `&` を付けて起動したときの SIGINT）は、bash の `trap` では捕まえられず、無視のまま
- **復元を検証する**（実行前に取った控えと 1 バイトも違わないこと、既定ではさらに `git diff`・`git diff --cached` が空であることを確認し、
  違えば exit 2 で大きく報告。index も見るのは、テストが `git rm --cached` すると作業ツリーの `git diff` には何も出ないため）。そのため既定では開始時にそのファイルが clean であることも要求する。
  復元できなかったときは控えを消さずに残し、RESTORE FAILED の行にその場所を出す（手で書き戻す。以前は終了時に控えごと
  作業ディレクトリを消していて、`--allow-dirty` では未コミットの内容を戻せなかった。issue #29）。後始末の間は INT・TERM・HUP を無視する（2 回目の Ctrl-C で、控えの場所を出す前に終わらないように）。
  ファイルを戻している `cp` が Ctrl-C で死んだときは、後始末がもう一度戻す（以前はやり直さず、変異が残った。issue #98）。`cp` だけが失敗したときも 1 回やり直す。
  テストが控えそのものを消していたときは、戻せないことと、ファイルが git の版と同じに戻っているかどうかを言い分けて、作業ディレクトリを消す。
  以前は、もう無い控えを「kept at」と案内していた（issue #37）。
  バイト列は戻っていて `git diff` だけが差を報告するとき（テストが mode を変えた・変異したファイルを `git add` した）は、控えはファイルと同じ中身なので消し、
  RESTORE FAILED の行でバイト列は戻っていると伝える（exit 2 のまま。以前は「copy it back by hand」と出して作業ディレクトリを残していた。issue #33）。
  `git checkout` は勧めない（ステージされた変異を戻してしまう）。
  未コミットの修正を試す時は `--allow-dirty` を付ける: 検証は控えとの比較だけになり、未コミットの変更はそのまま残る。
  強制終了（SIGKILL）されると `git checkout` では戻せないので、控えの場所を最初に stderr へ出す
  （実績: omotegae-project PR #81 の確認ゲート前に、この手順を手書きして控えの置き場所を取り違え、復元に一度失敗した）。
  clean なファイルでも控えの場所を出す（`a way back …; the file was clean, so git has it too` と、git にも元の版があると書く。`--quiet` では出さない）。
  強制終了で作業ディレクトリが残ったときに、それを名指すのはこの行だけなので（issue #35）。`--allow-dirty` では「the only way back」と書き、`--quiet` でも出す。どちらの文言にも `git checkout` は書かない。
  git が追跡していないファイルは、`--allow-dirty` なしでは断る（git では復元を確かめられず、強制終了の後に戻す手段も控えしかないため）。
  以前は clean の確認を通り、控えとだけ比べて「working tree clean」と出していた（issue #37）。
  git が答えられないファイル（今いる作業ツリーの外のパスなど）は、git のエラーを理由に断る（以前は「has uncommitted changes」と出していた。issue #40）。
  そのファイルのある作業ツリーで流すか、`--allow-dirty` を付ける
  git のコマンドは、どれもファイル名を glob ではなく文字どおりに読む（`GIT_LITERAL_PATHSPECS=1`）。関数で包んでいるので、テストのコマンドの環境には渡らない
- **no-op の変異を拒否する**。マッチしなかった変異はファイルを変えないままテストを通し、
  「ガードは覆われている」と誤読させる。実績: `perm => 'editable'` を足しただけの修正が
  `post_status => 'any'` のせいで実際には無効だった件は、この種の取り違えと紙一重だった。
  ファイルは元の改行のまま読み書きする（CRLF のファイルは、変異の間も CRLF のまま）。
  - 以前はテキストモードで読み書きしていたので、全行が LF になっていた
  - どの行にも当たらない `--delete-matching` でもファイルを書き直したので、no-op の拒否が効かず NOT CAUGHT と出ていた（issue #12）
  - 照合は改行を `\n` にそろえて行う（`$` も今までどおり効く。`--replace` の OLD も `--replace-file` と同じくそろえる）。差し替えた行は、置き換えた範囲の改行を引き継ぐ
  - 単独の CR と LF が混ざったファイルで、変異の結果、CR のすぐ後ろに LF が来るときは断る（exit 2。`mutate-commit-check.sh` も同じ）。2 つの改行が CRLF の 1 つに読まれ、変異の意図より 1 行少ないファイルをテストしていた（issue #40）。
    NEW の改行は OLD の中の最初の改行（無ければファイルの最初の改行）になるので、その CR が原因のこともある。すぐ後ろの LF を OLD に含め、OLD の改行をそれだけにすれば通る
  - UTF-8 でないファイルと、Python で読めない `--delete-matching` の正規表現は、理由を 1 行で出して exit 2 で止まる（以前は Python のトレースバックを出していた）
- **判定を言語化する**（CAUGHT / NOT CAUGHT / NOT CAUGHT BY THE NAMED TEST / BROKEN / NOT CAUGHT CLEANLY）。
  `--test-cmd` は対象テストに絞って渡す（判定は終了ステータスを見る）

`bash scripts/test-mutate-check.sh "$PWD/scripts/mutate-check.sh"` で本体のシナリオテスト（202件）が走る
（引数は絶対パス。テストは作業用リポジトリへ `cd` するので、相対パスだと全件が落ちる）。

### 何個もまとめて試す（`scripts/mutate-batch.py`）

ラウンドの修正のガードを何個も確かめるときは、変異の一覧を JSON に書いて `mutate-batch.py` に渡す。1 件ごとに
`mutate-check.sh` を呼ぶので、復元・復元の検証・no-op の拒否・判定はそのまま効く。手書きの Python のループには戻さない。

```bash
B=<Base directory for this skill>/scripts/mutate-batch.py

cat > /path/to/scratchpad/r2.json <<'EOF'
{
  "file": "includes/class-foo.php",
  "test_cmd": "composer test -- --filter Test_Foo",
  "mutations": [
    {"name": "R1-1 権限の確認", "replace": ["current_user_can( 'edit_post', $id )", "true"], "expect": "test_denies_others"},
    {"name": "R1-2 フィルターの登録", "delete_matching": "add_filter\\( 'foo_bar'"},
    {"name": "R1-3 空のときの早期 return", "replace": ["\tif ( empty( $ids ) ) {\n\t\treturn array();\n\t}\n", ""],
     "expect": "test_empty_ids", "only": true}
  ]
}
EOF
python3 -B "$B" /path/to/scratchpad/r2.json             # 1 件ごとに CAUGHT / NOT CAUGHT / ERROR の 1 行
python3 -B "$B" /path/to/scratchpad/r2.json --dry-run   # どの件もまだ当たるか（テストは走らせない）
```

- 各件は `"replace": [OLD, NEW]`（文字どおり。複数行でよい。一時ファイル経由の `--replace-file` で渡すので、シェルの引用符に悩まない）か、
  `"delete_matching": "<Python の正規表現>"` のどちらか 1 つ。各件には `name`・`file`・`test_cmd`・`expect`・`only`・`allow_errors`・
  `failure_line`・`allow_dirty` を書ける。トップに書けるのは `file`・`test_cmd`・`failure_line`・`allow_dirty` だけで、全件の既定になる（各件に書いた値が優先。型の誤りは、全件が上書きしていても断る）。
  ほかのキー（`expect`・`only` など）をトップに書くと JSON の誤りとして断る。`only` は `expect` と一緒に（無ければ JSON の誤りとして断る）。JSON は scratchpad に置く（リポジトリに置くと未追跡のファイルになる）。
  `name` は 1 行で、ほかの件と同じ名前にしない（OLD から作った名前も数える。どちらも JSON の誤りとして断る。以前は改行で 1 件 1 行が崩れ、同じ名前の件を見分けられなかった。issue #12）。
  `test_cmd` が無くても、環境変数 `MUTATE_CHECK_TEST_CMD` があれば `mutate-check.sh` がそれを使う（以前はこのスクリプトが断っていた）
- **OLD はファイルの中にちょうど 1 回**（重なる位置も数える。`aa` は `aaa` の中に 2 回）。0 回（古くなった件）と 2 回以上（`mutate-check.sh` は最初の 1 か所だけを変えるので、ガードと違う所を壊しうる）は
  ERROR にして、残りの件は続ける。手書きのループは `assert` で止まり、後ろの件が走らないまま終わっていた。
  数えるときは `mutate-check.sh` と同じく改行を `\n` にそろえるので、`\n` で書いた複数行の OLD は CRLF のファイルにも当たる
- 1 件ごとに、ファイルが件の前と 1 バイトも違わないかを自分の控えで比べる。違えば（強制終了など）控えから書き戻して止まる。
  その件は、テストの判定が何であっても ERROR として 1 行出し、集計にも数える（以前はどちらにも出ず、最初の件なら「none run」になった。issue #40）。
  止まる前に、それまでの件の集計を出す。`mutate-check.sh` がシグナルで死んでいれば、その名前（`killed by signal 9 (SIGKILL)`）も書き戻しの行に添える（以前はどちらも出なかった。issue #12・#37）。
  書き戻せなかったときは、件の前のバイト列を一時ディレクトリ（`mutate-batch-…`。このスクリプトの終わりに消える作業用のものとは別）に残して、その場所を出す。
  以前はメモリにしか無く、`allow_dirty` の件では未コミットの内容を取り戻す手段が無かった（issue #12）。
  `mutate-check.sh` の控えが残っていれば、その場所を出す行も `--verbose` なしで stderr に出す。復元に失敗したときは RESTORE FAILED の行、
  強制終了（SIGKILL）されたときは、走らせる前に出した `the pre-run copy of … is …` の行（`allow_dirty` の件と clean なファイルで文言が違う。issue #31・#33・#35）。
  どちらも `mutate-check.sh` が書く形のまま照合し、名指しした控えが `pre-run/` の中に実在するときだけ出す。
  こちらも書き戻せなければ、その控えから手で戻す（`allow_dirty` の件では未コミットの内容がそこにしか無い）。
  書き戻せたら控えは要らないので、案内に出る一時ディレクトリ（`pre-run/` の 1 つ上。`out.txt` も入っている）ごと消してよい。
  ただし「要らない」と言う前に、バイト列に出ないずれを確かめる。
  - ファイルの mode を件の前と比べる（git が追跡していないファイルでは、ほかに元の mode の記録が無い）
  - `allow_dirty` でない件では、git がまだ差を報告するか（index）も見る
  - ずれていれば、消す案内の代わりに、そのずれ（`its mode changed from 644 to 755` など）と `see git status -- <file>` を出す（issue #37）
  ただし控えの中身が書き戻した内容と違うとき（件の始まりにファイルが書き換わった。エディターの保存など）は、その書き換えは控えにしか無いので、消す案内はせず、比べるよう伝える。
  控えが読めないときは、読めないと出して、消す前に確かめるよう伝える（以前は「holds other bytes」と出していた。issue #35）。
  `--verbose` のときはこの行が 2 回出る（`--verbose` の出力は stdout へ、この行は stderr へ出るので、stdout をファイルに流しても控えの場所が画面に残る）。
  バイト列は戻っていて `git diff --quiet` だけが失敗したとき（テストが実行ビットを変えたなど）は、書き戻すものが無いので、その行を理由にその件を ERROR にして続ける（`mutate-check.sh` は控えを残さない）。
  このスクリプト自身が 1 件の途中で失敗したときも、その件を ERROR にして（比べるのは省かない）残りの件を続ける
- ファイルが元のままでも、`mutate-check.sh` が判定を出さずに終わって控えが残っていれば（復元の後・後始末の前に強制終了された）、その行と、
  控えをどうするか（消してよい・比べる・確かめる）を stderr に出し、その件を ERROR にして続ける（以前は何も言わず、一時ディレクトリが残った。issue #35）。
  判定を出して終わった件では見ない（控えは消えている）。走らせる前に出す控えの行は ERROR の理由にしない。シグナルで死んだ件の理由は `killed by signal 9 (SIGKILL)` のように出す
- Ctrl-C は端末から `mutate-check.sh` にも届き、その trap が戻す。こちらは待つだけで、走っている件が戻してから止まる
  （`subprocess.run` だと KeyboardInterrupt で子を殺し、変異が残る）。端末を閉じたときの SIGHUP も同じく待つ（以前は何も言わずに 129 で終わり、ファイルを比べなかった。issue #12）。
  起動時に無視されているシグナルは、無視のままにする（`nohup` の SIGHUP なら端末を閉じても止まらない。スクリプトの中で `&` を付けて起動したときの SIGINT も同じ。以前は SIGHUP だけで、INT・TERM は捕まえ直していた。issue #40）。
  無視はテストにも引き継がれる。SIGINT を送って試すテストは、`&` で起動したバッチの中では変異と関係なく落ちて CAUGHT に見えるので、テストの中でシグナルを既定に戻してから起動する
  Ctrl-C・SIGTERM・SIGHUP がこちらにだけ届いたときは、走っている件を最後まで待ち、その判定（CAUGHT・NOT CAUGHT）を残してから止まる。
  シグナルから 2 秒たっても件が走っていれば、その件の名前と、早く止めるコマンドの行を stderr に 1 度だけ出す。その行だけを貼って実行すると、`mutate-check.sh`、その下のすべてのプロセスの順に TERM を送る（貼った時点の `ps` からたどる）。
  - 以前の `pkill -TERM -P <pid>` は直下の子だけを止めた。`a && b` のような `test_cmd` ではそれは間の bash なので、ランナーが残り、元に戻したファイルの上で走り続けた（issue #40）
  - 先に `mutate-check.sh` に送る: bash は、待っているテストが終わるまで trap を走らせない
  - テストが先に終わると「落ちた」と読まれ、CAUGHT になる
  - 起動時に TERM が無視されていたら、HUP、INT の順で、無視されていないものを送る行にする（以前は TERM のままで、流しても何も止まらなかった。issue #98）。
    INT しか残っていないときは、1 回では止まらないことがある（シェルは、実行中のコマンドが INT で死ななければ続きを走らせる）。続いていれば同じ行をもう一度流す。
    `&` で起動されたテストは INT を無視して、元に戻したファイルの上で走り続けることがある
  止めた件は STOPPED と出し、集計にも数える（以前は数えなかった。issue #40）。バイト列は戻っていて git だけが差を見ているとき（テストが mode を変えた・stage した）は、
  `mutate-check.sh` の RESTORE FAILED の行（the bytes of … are back の形だけ）を理由に添える。
  以前は「the file is as before」とだけ出していた（issue #35）。ほかの形の RESTORE FAILED の行を添えて、正しい「as before」を消していたこともある（issue #37）
- 最後に件数と、捕まらなかった件の名前を出す。ほかのガードが同じ場面を守っている二重の守りもここに出るので、穴かどうかは読む人が決める。
  ASCII しか出せない出力先では、日本語の名前や出力をエスケープして出す（例外で止まらない）
- 終了コード: `0` 全件 CAUGHT（`--dry-run` は全件 APPLIES）/ `1` 捕まらない件あり / `2` ERROR の件・書き戻し・JSON の誤り
  （ERROR は何も判定していないので 1 より優先。書き戻しは、シグナルで止まったときでも `2`）/ `129` SIGHUP / `130` Ctrl-C / `143` SIGTERM。`--verbose` で各件の `mutate-check.sh` の出力も出す

`bash scripts/test-mutate-batch.sh "$PWD/scripts/mutate-batch.py"` でシナリオテスト（203件）が走る。

### コミットから作る検査（`scripts/mutate-commit-check.sh`）

作業ツリーではなく**コミットを読む検査**（`git archive <commit>` で作る配布 ZIP の検査。`.distignore` の除外・版の一致・トップのファイル・
リンク・そのまま配るファイルの blob など）は、作業ツリーを壊しても入力が変わらないので `mutate-check.sh` では試せない。
`mutate-commit-check.sh` は、変異を**ブランチを動かさない一時的なコミットオブジェクト**として作り（一時 index の上で `read-tree` →
`update-index --add` → `write-tree` → `commit-tree -p <base>`）、その sha を検査に渡して判定する。作業ツリー・index・HEAD・ブランチ・タグには触れない
（コミットはどの ref からも辿れず、書いた blob と一緒に gc で消える）。`.git/` の下に書くのはオブジェクトだけ: 一時 index は `core.splitIndex` を切って書き
（切らないと、書くたびに `.git/sharedindex.<sha>` が残った）、前後の確認の `git status` は `--no-optional-locks` で走らせる（付けないと、更新した stat の情報を
`.git/index` に書き戻した）。手で組み立てる手順には戻さない。

```bash
C=<Base directory for this skill>/scripts/mutate-commit-check.sh

# 許していないトップのファイルを足す（コミットに無いパスも足せる）。--expect は破った規則を名指す行に絞る
# （build-zip は `FAIL  <内容>` と出し、失敗のたびに `FAIL  no ZIP written` も出すので、`^FAIL` だけでは何も名指さない）
"$C" --put extra.txt /path/to/scratchpad/extra.txt \
     --expect-exit 1 --expect '^FAIL  .*extra\.txt' \
     --test-cmd 'bash bin/build-zip.sh --out /path/to/scratchpad/zip {sha}'

# 文字列を差し替える / 行を消す / ファイル・ディレクトリを消す / リンクを置く / モードを変える（組み合わせてよい。書いた順に当たる）
"$C" --replace readme.txt 'Stable tag: 2.0.9' 'Stable tag: 2.0.8' ...
"$C" --delete-matching includes/foo.php 'current_user_can' ...
"$C" --remove license.txt ...           # ディレクトリなら配下すべて
"$C" --symlink includes/link.php ../wc-am-client.php ...
"$C" --chmod bin/run.sh 644 ...

# 起点を変える / コミットを作って sha と差分の要約だけ出す（検査は走らせない）
"$C" --base v2.0.0 ... ; "$C" --dry-run --remove license.txt
```

- パスは**コミットの中のパス**（リポジトリの最上位から。今いるディレクトリによらない）。`--put` の `<src>` だけは今いるディレクトリからのパス。
  `./` は落とし、絶対パスと `..` は断る。git のコマンドはパスを glob ではなく文字どおりに読む（`[ab].php` が `a.php` に当たらない）
- `--replace`・`--delete-matching` は、作るコミットの中のファイル（起点の版に、それまでの変異を当てたもの）を読む。作業ツリーの未コミットの内容は混ざらない。
  行末の扱い・正規表現は `mutate-check.sh` と同じ（CRLF は CRLF のまま。`<old>` と正規表現は改行を `\n` として見る。`--delete-matching` は Python の正規表現）。
  内容は書いたまま入れる（`core.autocrlf`・attributes で変えない。CRLF や空のファイルを置く変異が LF に戻らない）。`--put` は、既にあるファイルならそのモードを保ち、
  新しいパスなら `<src>` の実行ビットで 100755 / 100644。`--chmod` もモードだけを変える（`update-index --chmod` は、`read-tree` で作った一時 index の項目を
  作業ツリーのファイルから読み直すので使わない。使うと、未コミットの変更や、古い `--base` に対して HEAD 側の中身がコミットに混ざった）
- **no-op の変異を拒否する**（exit 2。検査は走らない）: 当たらない `--replace`・`--delete-matching`、同じ中身の `--put`、同じモードの `--chmod`、無いパスの `--remove`、
  打ち消し合う組み合わせ（足して消す。最後のツリーが起点のツリーと同じ）。`update-index` は、無いパスの `--force-remove` や、今と同じ項目を書く `--cacheinfo`（同じ中身の `--put`・同じモードの `--chmod`）を何も言わずに exit 0 で終えるので、
  変異ごとに一時 index の項目が変わったかを見る（実績: `--add` を忘れた `update-index` が失敗し、HEAD と同じツリーのコミットで検査が PASS して「捕まらない」と読んだ。wcpdf-jp-v2 PR #5 で 2 件）
- `--test-cmd` の `{sha}` をすべて変異のコミットの sha に置き換えて `bash -c` で走らせる。`{sha}` の無い `--test-cmd` は断る（起点のまま検査して何も証明しない）。
  一時 index（`GIT_INDEX_FILE`）は検査のコマンドに渡さない
- 判定（終了コードは `mutate-check.sh` と同じ: `0` 捕捉 / `1` 捕捉できない / `2` セットアップの失敗・何も判定していない）:
  - **`--expect-exit <n>` を付ける**（配布 ZIP の検査は FAIL が 1、使い方の誤りが 2。付けないと 1〜125 を捕捉と数えるので、`--out` の誤りなどの exit 2 も CAUGHT になる）。
    126・127（実行できない）と 128 以上（シグナルで死んだ）は、`--expect-exit` と一致しない限り exit 2
  - `--expect <ERE>` で、破った規則を名指す FAIL の行が出力にあることも求める（無ければ NOT CAUGHT BY THE EXPECTED LINE）。`grep -E` で読めなければ走らせる前に exit 2。
    出力は `mutate-check.sh` と同じく、端末のエスケープを取り除き、UTF-8 でないバイトを置き換えてから照合する（以前は、語句の途中に色が挟まると外れた。issue #76）。
    `python3` が無い（または動かない）環境では、置き換えだけをしない。読めなかったときは NOTHING CONCLUDED（exit 2）
- 実行の前後で HEAD・ref（タグを含む）・index・`git status`（未追跡を含む）を比べる。このスクリプトは変えないので、違えば検査のコマンド（か同時に動いた何か）が変えたもので、
  判定の後に WORK TREE CHANGED と差を出して exit 2（実績: 変異を `git checkout` で戻すスクリプトが、まだコミットしていない修正まで巻き戻した。wcpdf-jp-v2 PR #5 の R1）。
  index は skip-worktree・assume-unchanged のフラグも比べる（`ls-files -v`。`--stage` にも `git status` にも出ない）。`git status` に出ているファイル
  （変更のあるもの・未追跡のもの）は中身も比べる（`cksum`。リンクは行き先。さらに書き換えても status の行は変わらない。`touch` だけなら変化と見なさない）。
  そのため、検査のコマンドが ignore されていない未追跡のファイルを書き換えても WORK TREE CHANGED になる（issue #44）。
  **このスクリプトの出力は、作業ツリーの外か ignore されたパスに書く**（`> mut.log` のように作業ツリーの未追跡のファイルへ送ると、自分の出力でその中身が変わり、
  `--dry-run` でも WORK TREE CHANGED になる。macOS では出力先のファイルを `/dev/stdout` から見分けられないので、比較から外せない）
- コミットの作者は git の設定のもの。無ければ固定の名前（`mutate-commit-check`）を使う。`commit.gpgSign` が設定されていてもコミットを書ける
  （git 2.54 の `commit-tree` は `commit.gpgSign` を読まない。`--no-gpg-sign` は、git が変わったときのために付けている）
- タグに関わる分岐（「タグのコミットからの ZIP の名前」など）は対象外。タグは作らない（クローンでも許可されない）
- 呼び出しは `bash` のスクリプトなので、Bash ツールの zsh で `path` を変数名にして PATH を壊す類の事故は起きない。何件も試すときも、ループを書かずに 1 件ずつ呼ぶか、`bash -c` の中で書く

`bash scripts/test-mutate-commit-check.sh "$PWD/scripts/mutate-commit-check.sh"` でシナリオテスト（154件）が走る（`TEST_BASH=/bin/bash` で bash 3.2 でも流せる）。

## R3: 最終ラウンド(R2 で APPROVE 条件[R1指摘の全解消 かつ 新規Critical/Highゼロ]を満たせなかった場合のみ)

R2 と同じ検証モードで実行し、対象は R2 修正差分のみ(`snapshot.sh save R3` → `snapshot.sh diff R2 R3`)。
R2 と同じ2条件(R1指摘の全解消・新規Critical/Highゼロ)で判定する。

- 両条件を満たす → **APPROVE、ループ終了**
- 満たさない場合 → **修正せずに停止**し、ユーザーに報告:
  「3ラウンドで収束しませんでした。設計レベルの問題の可能性があります。
  該当指摘: [一覧]。設計ドキュメントとの整合を含め個別に相談してください」

R3 を超えてループを続けてはならない。

## ループ終了後

ループを終えたら(APPROVE・R3 での停止のどちらでも) `snapshot.sh clean` でこのブランチのスナップショットの ref を消す
(各ラウンドの sha は R<n>.md に残る)。

APPROVE が出たら以下をユーザーに提示する:

1. 全ラウンドのサマリ(指摘数・修正数・backlog送り数)
2. 品質チェックの最終結果
3. 各ラウンドで実際に行った commit の一覧(sha・メッセージ)と、push 済みかどうか。
   commit が許可されていなかった場合は、作業ツリーに残っている修正の一覧(`git diff --stat`)
4. まだ commit / push していない変更がある場合は、ここで commit / push してよいか確認する
   (「前提」章の確認基準に該当しない限り、確認した上でそのまま進めてよい)
5. 次のステップの提案: PR作成は `start-task` スキル(または `dev-cycle`)に委譲できる旨、
   PR作成後は `fix-copilot-review` スキルで Copilot/Codex の指摘に対応する旨。
   その際「最終ゲートで出た指摘は Critical/High のみ修正、他は backlog」
   というルールを添える

## docs/review-baseline.md / docs/review-backlog.md(無ければ初回に作成)

`docs/review-criteria.md` にテンプレートがある場合はそれを使う(Codex/Copilot も同じテンプレートを
参照するため、独自フォーマットを作らない)。無い場合は以下のテンプレートで作成する。

`docs/review-baseline.md`:

```markdown
# レビューベースライン(許容済み指摘リスト)
レビュー時、ここに記載された項目は指摘しないこと。

## 形式
- [カテゴリ] 対象範囲 — 許容理由

## 許容項目
- [WPCS] (例)Yoda condition 非適用 — チーム規約で不採用
- [DB] (例)$wpdb 直接クエリは Repository クラス内に限り許容 — 抽象化済みのため
```

`docs/review-backlog.md`:

```markdown
# レビューバックログ(今回対応しない指摘)
| 追記日 | ID | 重大度 | 場所 | 内容 | 起票状況 |
|---|---|---|---|---|---|
```

初回作成時は例をコメントとして残し、実プロジェクトの許容項目はユーザーに確認して追記する。
backlog はラウンドごとに追記し、GitHub Issue 化するかはユーザーに確認する。Issue にするときは `backlog-issue` スキルを使う
(行の内容をコードで確かめ直して issue を立て、「起票状況」を書き戻す)。セルに `|` を書くときは、コードスパンの中でも `\|` と書く
(GitHub はコードスパンの中の `|` でも列を分け、「起票状況」の列が見えなくなる)。

## Codex / Copilot との役割分担

- 本スキル(review-loop)が実装直後・PR作成前のフルレビューを担当し、
  Critical/High/Medium を収束させてから PR を作る
- PR作成後の Codex / Copilot によるレビューは**独立した最終ゲート**であり、本スキルの
  範囲外。`docs/review-criteria.md` を共通基準として使うリポジトリでは、それらのレビューも
  `docs/review-criteria.md`・`docs/review-baseline.md`・`docs/reviews/<branch>/R*.md` を踏まえて
  行われる前提のため、本スキルの各ラウンドでそれらのファイルを最新に保つこと(特に R1.md〜R3.md は
  Codex/Copilot が重複指摘を避けるために読む)
- 最終ゲートで出たコメントへの対応は `fix-copilot-review` スキル(または `dev-cycle` のゲート
  ラウンド)に委譲する

## 注意事項

- レビューと修正は同一セッションで行う(コンテキスト維持が収束の前提)。
  セッションを跨ぐ場合は `--resume` で再開してからこのスキルを使う
- レビューは PHPCS / PHPStan / PHPUnit / ESLint 等の機械的な指摘をなぞるのではなく、
  品質チェックの結果を土台にしつつ、CLAUDE.md およびレビュー基準に照らして判断する
- 対象プロジェクトが WordPress プラグインの場合、`wporg-plugin-check` や
  `wc-*` 系スキルが利用可能ならレビュー観点の参照として併用してよい。
  ただし指摘の重大度判定は本スキル(または `docs/review-criteria.md`)の定義を優先する
- レビュー範囲の拡大(「ついでに全体も見て」等)を求められた場合は、
  本ループとは別タスクとして扱い、ループの差分スコープを崩さない
- main にマージ済みの DB スキーマ・マイグレーションの編集を差分が含む場合、および CLAUDE.md の
  絶対ルールに反する差分は、理由を問わず High 以上として扱う
