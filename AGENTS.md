# Instructions for AI agents

This file contains additional instructions for AI agents working on the bootc-dev workspace.

**Note**: This file extends the canonical instructions in `bootc/AGENTS.md`.
Please read `bootc/AGENTS.md` first for the base guidelines.

## CRITICAL instructions for generating commits

### Signed-off-by and Assisted-by

**CRITICAL**: All commits MUST include both:
- A `Signed-off-by` line
- An `Assisted-by: TOOLNAME (MODELNAME)` line (when AI assistance was used)

**Important context**: The canonical `bootc/AGENTS.md` states that LLMs MUST NOT
automatically include a `Signed-off-by` on commits. However, in the bootc-dev
workspace, we have established a workflow where:

1. **Human review is required**: All commits are reviewed by humans before push
   (see "Pre-push checklist" and "Git push requires user confirmation" below)
2. **Human approval for push**: Push operations require explicit human approval
3. **Signed-off-by and Assisted-by as part of review process**: Adding Signed-off-by
   and Assisted-by is part of the human review and approval workflow

Therefore, when you add `Signed-off-by` and `Assisted-by` lines as part of the
pre-push checklist and before human approval for push, this is considered equivalent
to explicit human action, as the human will review and approve the commit message
(including both Signed-off-by and Assisted-by) before push.

**Workflow**:
- When creating commits for PRs, include both `Signed-off-by` and `Assisted-by` lines
- Use `git commit --amend --signoff` or `git commit --signoff` to add the signoff
- Add `Assisted-by: TOOLNAME (MODELNAME)` to the commit message (e.g., `Assisted-by: Cursor (Auto)`)
- The human will review the commit message (including both Signed-off-by and Assisted-by) before push
- Push only occurs after explicit human approval

## CRITICAL: Git push requires user confirmation

**NEVER execute `git push` or `git push --force` without explicit user approval.**

Before pushing any commits to a remote repository, you MUST:
1. Show the user what will be pushed (commits, branch name, remote)
2. Explicitly ask for confirmation to push
3. Wait for the user's approval before executing the push command

This applies to all push operations, including:
- `git push`
- `git push --force` / `git push -f`
- `git push origin <branch>`
- Any other command that sends commits to a remote repository

## Pre-push checklist

Before pushing code for the first time in a PR, you MUST:

1. **Review code and comments**: Always review both the code content
   and comment content before the first push of a PR. Ensure that:
   - Code logic is correct and follows project conventions
   - Comments are accurate and helpful
   - No unnecessary or misleading comments are included

2. **Validate check**: Always run validate before pushing:
   ```bash
   cd bootc
   make validate
   # Or
   just validate
   ```
   This runs format checks and clippy with CI-equivalent settings.
   
   If running on macOS (where native build may fail due to Linux-specific
   dependencies), use a container via the provided script:
   ```bash
   ./scripts/build_in_fedora.sh --validate
   # Or for remote execution:
   ./scripts/build_in_fedora.sh -r <remote-host> --validate
   ```
   This ensures that the code passes the same checks that will run
   in GitHub Actions CI.

3. **Signed-off-by and Assisted-by**: Ensure all commits include both:
   - A `Signed-off-by` line (see "Signed-off-by and Assisted-by" section above for context)
   - An `Assisted-by: TOOLNAME (MODELNAME)` line when AI assistance was used
     (e.g., `Assisted-by: Cursor (Auto)`)
   Use `git commit --amend --signoff` or `git commit --signoff` to add the signoff,
   and always include `Assisted-by: TOOLNAME (MODELNAME)` when AI tools were used.
   Both are added automatically as part of the pre-push checklist, and the human
   will review and approve them before push.

4. **Commit scope verification**: Before committing, verify that only files
   related to the PR's functionality are included:
   ```bash
   cd bootc
   # Check which files will be included in the commit
   git status
   git diff --cached --name-only
   
   # Check all changes in the branch compared to origin/main
   git diff origin/main...HEAD --name-only
   
   # For each file, verify it's related to the PR's functionality
   # Remove unrelated files if they were accidentally staged:
   git restore --staged <unrelated-file>
   ```
   
   **Common unrelated files to watch for:**
   - Files from infra repository sync (`.bootc-dev-infra-commit.txt`, `AGENTS.md`, `REVIEW.md`)
   - Files from other merged PRs (check commit history with `git log origin/main..HEAD`)
   - Files from automatic updates (dependency updates, generated files)
   
   **If unrelated files are found:**
   - If they're in a separate commit: Consider rebasing to exclude them
   - If they're in the same commit: Unstage them with `git restore --staged <file>`
   - If they're from merged PRs: Consider creating a new branch from the latest main

5. **Submodule exclusion**: Do NOT include submodule updates (e.g., `bootc`) in
   bootc-dev repository commits. Submodule updates should be managed separately.
   
   If `git status` shows the submodule as modified:
   ```bash
   # Unstage the submodule
   git restore --staged bootc
   
   # Or reset submodule to committed state
   git submodule update --init
   ```

## Reference

For the canonical AI agent instructions maintained by the bootc project,
see `bootc/AGENTS.md`. The canonical instructions take precedence, and this
file provides workspace-specific extensions and clarifications that work
within the framework of the canonical instructions.


