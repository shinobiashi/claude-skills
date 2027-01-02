---
name: wp-org-release
version: "1.3.0"
description: "Use when publishing or releasing a WordPress plugin to the WordPress.org plugin directory: initial submission, responding to a plugin review and uploading a corrected version (including the undocumented \"Additional Information\" field on the submission form), SVN workflow (trunk/tags/assets), readme.txt management, banner/icon/screenshot assets, Stable tag updates, running Plugin Check on the distribution ZIP (scripts/plugin-check-zip.sh), and trial-running a changed GitHub Actions deploy workflow without publishing anything (scripts/deploy-trial.sh)."
compatibility: "Targets WordPress.org SVN-based plugin repository. Requires SVN client. Tested with WP-CLI 2.x and @wordpress/scripts for ZIP generation."
---

# WP.org Plugin Release

## When to use

Use this skill when:

- Submitting a plugin to WordPress.org for the first time
- Responding to a plugin review (uploading a corrected version)
- Releasing a new version of an existing WordPress.org plugin
- Updating readme.txt content (description, changelog, FAQ)
- Managing plugin directory assets (banners, icons, screenshots)
- Troubleshooting SVN commit or tagging issues
- Changing a GitHub Actions workflow that deploys to WordPress.org (step 8)

## Inputs required

- Plugin slug (WordPress.org directory name, e.g. `my-plugin`)
- Version number to release (e.g. `1.2.0`)
- SVN URL: `https://plugins.svn.wordpress.org/my-plugin/`
- WordPress.org username with commit access to the plugin

## Procedure

### 1) Pre-release checklist

Before touching SVN, verify all of the following:

- [ ] `readme.txt` has all required headers (see references)
- [ ] Plugin file `Stable tag:` matches the version being released
- [ ] `Version:` in plugin header matches `Stable tag:` in readme.txt
- [ ] `Tested up to:` matches between the main plugin file header and readme.txt — Plugin Check (PCP) now flags a mismatch; keep it current with core (7.0, moving to 7.1)
- [ ] License is GPL v2 or later (WordPress.org requirement)
- [ ] No hardcoded external service URLs without disclosure
- [ ] All user-facing strings are translatable
- [ ] No debug code (`var_dump`, `print_r`, `console.log`) left in production files
- [ ] Plugin Check (PCP) passes on the **distribution ZIP**, not the source tree — run
      `scripts/plugin-check-zip.sh --zip <zip>` (step 3b): no ERROR left, and every WARNING either fixed or
      confirmed as a false positive. The submission form requires confirming this via checkbox

See: `references/review-checklist.md`

### 2) Update readme.txt

Ensure `readme.txt` is valid and complete:

```
=== My Plugin ===
Contributors:      myusername
Tags:              tag1, tag2, tag3
Requires at least: 6.4
Tested up to:      7.1
Stable tag:        1.2.0
Requires PHP:      7.4
License:           GPLv2 or later
License URI:       https://www.gnu.org/licenses/gpl-2.0.html

Short description (max 150 characters, no markup).

== Description ==

Full description here.

== Installation ==

1. Upload the plugin files to `/wp-content/plugins/my-plugin`
2. Activate the plugin through the 'Plugins' screen in WordPress

== Changelog ==

= 1.2.0 =
* Added: New feature X
* Fixed: Bug in Y

= 1.1.0 =
* Initial release

== Upgrade Notice ==

= 1.2.0 =
Important security fix. Upgrade immediately.
```

See: `references/readme-txt-format.md`

### 3) Generate plugin ZIP

```bash
# Using @wordpress/scripts
npm run plugin-zip

# Or using WP-CLI
wp dist-archive . --plugin-dirname=my-plugin
```

Run Plugin Check on it (step 3b) and test it by installing on a clean WordPress site before releasing.

### 3b) Run Plugin Check on the ZIP

Check the ZIP you will upload, not the source tree: the source holds development files the ZIP leaves
out, and the ZIP may lack files the source has. `scripts/plugin-check-zip.sh` (in this skill's
directory) does the whole round trip in the project's wp-env. Plugin Check 1.6.0 or later (the first with
`--format=strict-json`) must be active there (`https://downloads.wordpress.org/plugin/plugin-check.zip` in
`plugins` of `.wp-env.json`); the script stops on an older one.

```bash
P=<Base directory for this skill>/scripts/plugin-check-zip.sh   # run from the directory that holds .wp-env.json
"$P" --zip dist/my-plugin-1.2.0.zip
"$P" --build 'npm run plugin-zip' --zip my-plugin.zip            # build first; refuses a ZIP the build did not (re)write
"$P" --zip dist/my-plugin-pro.zip --ignore-codes no_plugin_readme,plugin_updater_detected   # not distributed on wordpress.org
"$P" --summarize <saved results.json>                            # count saved results again (from --keep)
```

What it does:

1. Checks the ZIP's entries: exactly one top-level directory (the slug, or `--slug`, which must match it),
   no absolute, `..` or backslash names, no two names that differ only in case (one file on macOS and
   Windows), no symbolic links, and a top-level PHP file with a `Plugin Name:` header. After extracting,
   the number of extracted files must match the number of file entries in the ZIP
2. Extracts it on the host into a fresh `<wp-env install path>/WordPress/plugin-check-zip.XXXXXX/`
   (`tests-WordPress/` with `--env tests-cli`). wp-env mounts that directory at `/var/www/html`, so the
   container reads the files where they are. It is not under `wp-content/plugins/`, where the plugin under
   development is mounted with the same slug, and an `.htaccess` denies HTTP to it
3. Runs `wp plugin check <that directory> --slug=<slug> --format=strict-json` in the `cli` (or `tests-cli`)
   container. Only the static checks run: Plugin Check runs its runtime checks only for an active plugin
4. Counts the findings by type and code, lists every ERROR (`--verbose`: every WARNING too), and exits
   0 when there is no ERROR, 1 when there is one or the check could not be run or read, 2 on a usage error.
   The work directory is removed at the end, also on failure, Ctrl-C, TERM, HUP and when the output is piped
   into a reader that stops early (`| head`) (`--keep` keeps it). A signal stops the build and `npx wp-env run`
   on the host at once; a command already running in the container is not stopped by it and runs until it
   ends, its results discarded with the work directory

The first line names the ZIP, the number of files, the main file, the slug, the Plugin Check version and
the environment; `ignored codes:` and `extra wp plugin check options:` lines follow when those were
used. Quote them as "the verification you ran" in a review reply (step 2b).

After `--`, only options that select which checks run are passed: `--checks=...`, `--categories=...`,
`--include-experimental` and `--mode=new|update`, and the output says it is not the default full run.
`--categories` needs Plugin Check 2.2.0 or later: older versions accept an unknown category and run no
check, so a misspelt one would report no errors.
Options that hide or filter findings (`--ignore-errors`, `--ignore-warnings`, `--severity` and its
variants, `--exclude-*`, `--use-pcpignore`), `--ai` (sends the code to an AI service and does not change
the strict-json results) and the options the script sets itself are refused. `--ignore-codes` is the
script's own option and is always printed.

What running it by hand got wrong, and the script no longer does:

- Placing the plugin in `wp-content/plugins/` under another name (to keep the development copy) floods the
  results with `WordPress.WP.I18n.TextDomainMismatch`: the expected text domain comes from the folder name.
  The script passes the directory by path with `--slug`
- Extracting into the container's `/tmp` and renaming into `plugins/` fails with "Cross-device link".
  The script extracts on the host into the mounted directory
- `--format=csv` has no file names. The script reads `strict-json` and counts by code
- Passing through options such as `--ignore-errors` or `--severity` produces a result that looks like the
  full check. Plugin Check hides errors for any non-empty `--ignore-errors` value, `=false` included

Write the project's values in its CLAUDE.md: the build command and the ZIP it writes, `--ignore-codes` with
the reason (a build not distributed on wordpress.org: no `readme.txt`, an `Update URI` header), and the
WARNINGs accepted after review, so the next run is compared with them.

When it stops:

- **not visible in the container**: wp-env does not mount `<install path>/WordPress` at `/var/www/html`
  (a local `core` in `.wp-env.json`, or a runtime other than docker). The script needs wp-env's own core
- **did not finish**: wp-env is not running (`npx wp-env start`) or Plugin Check is not active
- **could not read the Plugin Check results**, starting with `Deprecated:` or `Warning:`: PHP printed a
  notice into the output. Set `WP_DEBUG_DISPLAY` to `false` under `config` in `.wp-env.json`, or fix the notice
- **printed warnings**: the results may be incomplete. Read the warnings; `--keep` keeps the files
- A note about **other work directories**: an interrupted run left them under `<install path>/WordPress/`.
  Remove them by hand when no run is active

### 4) SVN workflow — first-time setup

```bash
# Check out the full SVN repo (takes time for large plugins)
svn checkout https://plugins.svn.wordpress.org/my-plugin/ /path/to/svn/my-plugin

# Or check out only trunk to save time
svn checkout https://plugins.svn.wordpress.org/my-plugin/trunk /path/to/svn/my-plugin/trunk
```

See: `references/svn-workflow.md`

### 5) SVN workflow — releasing a new version

```bash
# 1. Sync your local trunk with the current state
svn update trunk/

# 2. Copy your plugin files to trunk (exclude dev-only files)
rsync -av --exclude='.git' --exclude='node_modules' --exclude='tests' \
    --exclude='.github' --exclude='vendor' \
    /path/to/your/plugin/ trunk/

# 3. Check status
svn status trunk/

# 4. Add any new files
svn status trunk/ | grep '^?' | awk '{print $2}' | xargs svn add

# 5. Remove deleted files
svn status trunk/ | grep '^!' | awk '{print $2}' | xargs svn delete

# 6. Commit trunk
svn commit trunk/ -m "Release version 1.2.0"

# 7. Create the version tag by copying trunk
svn copy https://plugins.svn.wordpress.org/my-plugin/trunk \
         https://plugins.svn.wordpress.org/my-plugin/tags/1.2.0 \
         -m "Tagging version 1.2.0"
```

See: `references/svn-workflow.md`

### 6) Update plugin assets

Plugin assets (banners, icons, screenshots) live in the SVN `/assets/` directory, which is separate from the plugin code:

```bash
# Check out only the assets directory
svn checkout https://plugins.svn.wordpress.org/my-plugin/assets /path/to/svn/my-plugin/assets

# Add or update files
cp ~/images/banner-1544x500.png assets/
cp ~/images/icon-256x256.png assets/

svn add assets/banner-1544x500.png   # if new
svn commit assets/ -m "Update plugin banner and icon"
```

Required asset files and their dimensions:

| File | Dimensions | Format |
|------|-----------|--------|
| `icon-256x256.png` | 256×256 px | PNG or JPG |
| `icon-128x128.png` | 128×128 px | PNG or JPG |
| `banner-1544x500.png` | 1544×500 px | PNG or JPG |
| `banner-772x250.png` | 772×250 px | PNG or JPG |
| `screenshot-1.png` | Any | PNG or JPG |

See: `references/plugin-assets.md`

### 7) Verify the release

After SVN commit:

1. Check the plugin page: `https://wordpress.org/plugins/my-plugin/`
2. Confirm `Stable tag:` is reflected — **plugin version updates go through a
   WordPress.org check that can take up to 24 hours** before the new version is
   served (plugin API `version`, ZIP build, and update notifications). Do not
   treat a slow switch as a failed release, and do not re-commit to force it;
   poll the plugin info API once every few hours at most:
   `https://api.wordpress.org/plugins/info/1.0/<slug>.json`
3. Schedule releases with this lag in mind: commit the tag at least one day
   before any announced release date/time so the 24-hour check completes first
4. Test auto-update from an older version on a staging site

```bash
# Test with WP-CLI on staging
wp plugin install my-plugin --force
wp plugin update my-plugin
```

### 8) Trial-run a changed deploy workflow

A pull request's CI does not run the workflow that deploys to WordPress.org, so a mistake in it shows up at
the next release. Run it from the branch before merging, with a version that is already published:
`10up/action-wordpress-plugin-deploy` (read at 2.3.0) checks out SVN, finds `tags/<version>/`, prints
`Version <version> of plugin <slug> was already published` and ends before `svn commit`. With a version that
is **not** in `tags/`, the same run publishes it.

Before the first trial, read the workflow:

- It has a `workflow_dispatch` trigger with an input for the version, and the file is on the default branch too
  (GitHub dispatches no other)
- The action is pinned to a full commit SHA whose `deploy.sh` stops for a published version, before anything is
  committed. 2.3.0 is `54bd289b8525fd23a5c365ec369185f2966529c2`. A tag or a branch (`@stable`) can move between
  your reading and the run, and `pre` does not look at the action: pin it on the branch before the trial. For
  another revision, read what it does first. Look for the test of the directory, the message and an `exit`, in
  this order, and for no `svn commit` above them:

  ```bash
  gh api 'repos/10up/action-wordpress-plugin-deploy/contents/deploy.sh?ref=<commit SHA>' \
    -H 'Accept: application/vnd.github.raw' | grep -n -E 'tags/\$VERSION|already published|exit|svn commit'
  ```

- The input reaches the action as `VERSION` in `env:`, as it is (no `v` in front), and `SLUG` is set there to the
  slug that `pre` gets. Without `VERSION`, the action takes the name of the ref that was dispatched as the
  version; without `SLUG`, the name of the repository. What `pre` checked then says nothing about the run
- Only the action's `deploy.sh` stops early. Every other step really runs: one that creates a GitHub Release,
  sends a notification or calls `svn` itself is not safe to trial this way

Then, in this order, in the repository of the workflow. Keep the single quotes when you fill in `<…>`, and write
a `'` inside a value as `'\''`:

1. Take the latest published version, and check it right before the run:

   ```bash
   bash '<Base directory for this skill>/scripts/deploy-trial.sh' pre '<slug>' '<version>'
   ```

   Exit 1 means that the version would be published: do not start the run. Exit 2 means that it could not be
   told: do not start it either. Note the number on the last line, `REV=`
2. **Ask the user before every run.** It hands the SVN credentials to a workflow that nobody has merged yet.
   Name the branch, the version and what `pre` printed
3. Push the branch, start the run, and wait for it (`version` is the name of the workflow's input):

   ```bash
   gh workflow run '<deploy workflow>.yml' --ref '<branch>' -f 'version=<version>'
   gh run list --workflow '<deploy workflow>.yml' --event workflow_dispatch --limit 3
   gh run watch '<run id>'
   ```

4. Check the run:

   ```bash
   bash '<Base directory for this skill>/scripts/deploy-trial.sh' check '<run id>' --rev '<REV>' \
     --slug '<slug>' --version '<version>' --ref '<branch>'
   ```

`check` prints one line per item, `OK`, `FAIL` or `UNKNOWN` (could not be judged), and ends with `DONE` (exit 0),
`FAIL` (1) or `UNKNOWN` (2). It looks at the conclusions of the run and of each job that was not skipped,
the event, the branch's tip, the "already published" line (exactly one), "Committed revision" (none), annotations of the level warning or failure (none) and the last
changed revision of the plugin's SVN directory (still `REV`), and prints each job's `GITHUB_TOKEN` permissions for
you to read. Add what the change is about; each option can be given more than once:

| Option | Holds when |
|---|---|
| `--secrets-only-in 'SVN Deploy'` | `SVN_USERNAME` and `SVN_PASSWORD` are both in the `env:` of that job, and neither is in that of another |
| `--forbid 'SVN Deploy=npm ci\|setup-node'` | no line of that job's log matches, the source of its `run:` steps included |
| `--expect 'Build ZIP=package-manager-cache: false'` | a line of that job's log matches; the source of `run:` steps does not count |
| `--same 'SHA-256: ([0-9a-f]{64})'` | the group has one value on all lines that match, in two jobs or more |

(In the table, `\|` is a plain `|`.) A job is named as in the run, a matrix job with its values. The names of steps
are not in the log, only their headings: `##[group]Run <action, or first line of the script>`. A heading counts
for `--expect` too, so a script of one line, `run: test -f x && echo ready`, always has a line for `ready`: put `^` in
front of what the command prints. Jobs of the same name are read as one, and a run that deploys two plugins always
fails, with two `already published` lines. Write the
project's set of options in its CLAUDE.md: what the log should show is easy to miss when it is only read (a first
trial of a split workflow had `package-manager-cache: true`, and no list said to look for it).

If the workflow changes after the trial, trial it again: `--ref` fails when the branch has moved on.

What a trial does not show:

- The copy to `trunk/`, the assets and `svn commit`. Look for `Copying files` and `Committed revision` in the log
  of the next real deploy
- Credentials passed under names other than `SVN_USERNAME` / `SVN_PASSWORD`, or as an input (`with:`)
- Earlier attempts of a run that was re-run: `check` reads the last one (and says so)

---

## First-time Submission Flow

### Step 1: Apply for a WordPress.org Account

If you don't have one: `https://login.wordpress.org/register`

### Step 2: Submit the Plugin

Go to: `https://wordpress.org/plugins/developers/add/`

The submission form (as of 2026) requires confirming a series of checkboxes
before the upload control is usable:

1. **Pre-submission confirmations**: you have read the Developer FAQ and the
   Plugin Directory Guidelines, and the plugin has been **tested with the
   Plugin Check plugin** with all issues resolved (false-positives excepted).
   Run it on the ZIP you upload (step 3b)
2. **Naming and ownership (Guideline 17)**: the name is distinctive and not
   confusingly similar to existing plugins/projects/trademarks — generic names
   ("AI Writer", "Image Optimization") are rejected even if the slug is free;
   prefix with your own brand instead. Names *beginning* with a company/
   project/trademark name may only be submitted by the verified owner
   (ownership is verified via the WordPress.org account email — update the
   profile first if needed). Non-owners must place the third-party name at
   the end with clear distinction (e.g. "MyPlugin – Foo for Acme")
3. **Trialware (Guidelines 5 & 6)**: confirm the code contains no artificial
   limitations — no paywalls, license/feature gating, time-limited trials,
   or usage cutoffs on functionality implemented in the plugin itself
4. **Submission acknowledgement**: non-compliant submissions may be rejected;
   hosting is conditional on continued guideline compliance

Categories of plugins that are **not accepted at all** (do not submit):

- Arbitrary code insertion/execution: PHP/JS editors, file managers, AI tools
  that execute generated code on the site (escaped HTML insertion is fine)
- Plugins downloading executable code from external sources (Guideline 8)
- Plugins whose functionality is already represented by hundreds of comparable
  plugins with no meaningful differentiation (Guideline 18)

Then upload the `.zip` (**max 10 MB**) and wait for the review email —
typically 1-10 days, with a target of 5 business days.

The form also has an **"Additional Information"** free-text field next to the
file input. It has no help text or placeholder, so its purpose is easy to
misread: see "Step 2b" below for what it actually does and what to write in it.

Notes after submitting:

- The slug is derived from `Plugin Name:` in the main plugin file. It can be
  changed **once** from the submission page before review begins; after that,
  email `plugins@wordpress.org` (or reply to the review email). Once approved,
  the slug is permanent
- The most common review failures are unescaped output, unsanitized input,
  and form processing without a nonce

Since 2026-03 an official Plugin Directory MCP server also lets you validate and submit plugins via AI/MCP tooling (`https://developer.wordpress.org/plugins/wordpress-org/using-the-mcp-server/`) — but submissions still go through the same human review as the web form.

### Step 2b: Responding to a Review

When the review team asks for changes, the plugin moves to `pending` and you
get an email listing the issues. **Corrected versions are uploaded from the
submission page, not emailed**: `https://wordpress.org/plugins/developers/add/`
shows an **"Upload updated "<Plugin>" plugin for review."** control for each
plugin of yours that is still in review. You can re-upload at any time.

That form carries the same **"Additional Information"** textarea as the initial
submission form. What it actually is, per the directory's own source
(`plugin-directory/shortcodes/class-upload.php` and `class-upload-handler.php`
in the `WordPress/wordpress.org` repository):

- It is a plain `<textarea name="comment">` with **no help text, placeholder, or
  length limit**. The `rows="3"` sizing signals a short note, not an essay
- On submit, the handler stores it via `Tools::audit_log()` as an entry titled
  `Upload Comment for <link to the uploaded ZIP>`, attached to the plugin post.
  **Reviewers read it in their admin tool next to the file you uploaded**
- It is **not an email and sends no notification**. Do not rely on it alone to
  tell the reviewer you have responded — also reply in the review email thread

So write it as a changelog aimed at the reviewer, not as a letter: no greeting,
no signature, one numbered point per item in the review email, in the reviewer's
own order and wording. Quote the exact `file.php:123` locations they cited when
the fix is a removal, and name the verification you ran (Plugin Check with its
full flags, PHPCS sniff names) rather than claiming the code is fine. The first
lines `scripts/plugin-check-zip.sh` prints (Plugin Check version, slug, options,
counts by code) can be quoted as they are.

Gotchas:

- **An identical ZIP is rejected.** The handler compares `sha1_file()` against
  the `uploaded_zip_hash` post meta and fails with "You've already uploaded that
  ZIP file." Bump the version and rebuild; do not re-upload the reviewed file
- Build the ZIP the same way you would for release (see step 3) and verify it
  before uploading with `scripts/plugin-check-zip.sh --zip <zip>` (step 3b) —
  Plugin Check must be run against the **extracted ZIP**, not the source tree,
  or you will be reading errors from files you do not ship
- The review team aims to reply within ten business days; a plugin with code
  issues takes as long as the back-and-forth takes

### Step 3: After Approval

You will receive an email with SVN access:
```
SVN URL: https://plugins.svn.wordpress.org/my-plugin/
```

Follow steps 4-6 above to commit your plugin.

---

## Verification

- Plugin page is accessible at `https://wordpress.org/plugins/my-plugin/`
- Version number shown matches the released `Stable tag`
- Downloading the plugin from WordPress.org and installing produces expected results
- Auto-update works correctly from a previous version

## Failure modes / debugging

- **SVN authentication fails**: Use `svn info` to confirm credentials; use `--username` and `--password` flags
- **Tag not appearing**: Ensure `svn copy` used remote-to-remote URL format (not local path)
- **Plugin not updating on .org**: Check `Stable tag:` in `readme.txt` matches the tag in SVN exactly
- **Assets not showing**: Assets must be in `/assets/` (not in trunk); may take up to 1 hour to propagate
- **Review rejected**: See `references/review-checklist.md` for common rejection reasons

## Escalation

- For plugin guideline questions: `https://developer.wordpress.org/plugins/wordpress-org/`
- For SVN access issues: `https://wordpress.org/support/forum/wp-advanced/`
- For translation infrastructure: `https://make.wordpress.org/polyglots/`
