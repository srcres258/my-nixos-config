import { spawnSync } from "node:child_process";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const PROBE_TIMEOUT_MS = 5_000;
const GPG_KEY = "user.signingkey";

interface UnlockAttempt {
	code: number;
	verified: boolean;
}

function hasGitCommit(command: string): boolean {
	return /(?:^|[;&|()\n])\s*(?:env\s+)?git(?:\s+[^;&|()\n]+)*\s+commit\b/i.test(command);
}

function hasExplicitSigning(command: string): boolean {
	return /(?:^|\s)(?:-S(?:[^\s;&|()]+)?|--gpg-sign(?:=[^\s;&|()]+)?)(?=\s|$)/i.test(command);
}

function hasExplicitNoSigning(command: string): boolean {
	return /(?:^|\s)--no-gpg-sign(?:\s|$)/i.test(command);
}

function hasInlineSigningConfig(command: string): boolean {
	return /(?:^|\s)-c\s+commit\.gpgsign=true(?:\s|$)/i.test(command);
}

function commandSigningKey(command: string): string | undefined {
	const longOption = command.match(/(?:^|\s)--gpg-sign=([^\s;&|()]+)/i);
	if (longOption?.[1]) return longOption[1];

	const shortOption = command.match(/(?:^|\s)-S([^\s;&|()]+)/i);
	if (shortOption?.[1]) return shortOption[1];

	return undefined;
}

async function isSignedCommit(pi: ExtensionAPI, command: string, cwd: string): Promise<boolean> {
	if (!hasGitCommit(command) || hasExplicitNoSigning(command)) return false;
	if (hasExplicitSigning(command) || hasInlineSigningConfig(command)) return true;

	const configured = await pi.exec("git", ["config", "--bool", "--get", "commit.gpgsign"], {
		cwd,
		timeout: 1_000,
		maxBuffer: 4_096,
	});
	return configured.code === 0 && configured.stdout.trim().toLowerCase() === "true";
}

async function configuredSigningKey(pi: ExtensionAPI, command: string, cwd: string): Promise<string | undefined> {
	const commandKey = commandSigningKey(command);
	if (commandKey) return commandKey;

	const configured = await pi.exec("git", ["config", "--get", GPG_KEY], {
		cwd,
		timeout: 1_000,
		maxBuffer: 4_096,
	});
	const key = configured.stdout.trim();
	return key || undefined;
}

async function probeSigningKey(
	pi: ExtensionAPI,
	key: string | undefined,
	cwd: string,
): Promise<boolean> {
	const args = ["--batch", "--no-tty", "--pinentry-mode", "cancel"];
	if (key) args.push("--local-user", key);
	args.push("--detach-sign", "--output", "/dev/null", "/dev/null");

	const result = await pi.exec("gpg", args, {
		cwd,
		timeout: PROBE_TIMEOUT_MS,
		maxBuffer: 8_192,
	});
	return result.code === 0;
}

function refreshAgentTty(env: NodeJS.ProcessEnv): void {
	spawnSync("gpg-connect-agent", ["updatestartuptty", "/bye"], {
		stdio: "ignore",
		env,
	});
}

async function unlockWithPinentry(
	ctx: ExtensionContext,
	key: string | undefined,
	cwd: string,
	refreshTty: boolean,
): Promise<UnlockAttempt> {
	if (ctx.mode !== "tui") return { code: 1, verified: false };

	const result = await ctx.ui.custom<UnlockAttempt>(
		(tui, _theme, _keybindings, done) => {
			const env = { ...process.env };
			if (refreshTty) refreshAgentTty(env);

			tui.stop();
			let code = 1;
			try {
				const args = ["--pinentry-mode", "ask"];
				if (key) args.push("--local-user", key);
				args.push("--detach-sign", "--output", "/dev/null", "/dev/null");

				const processResult = spawnSync("gpg", args, {
					cwd,
					env,
					stdio: "inherit",
				});
				code = processResult.status ?? 1;
			} finally {
				tui.start();
				tui.requestRender(true);
			}

			done({ code, verified: false });
			return { render: () => [], invalidate: () => {} };
		},
		{
			blocked: { kind: "auth", message: "Waiting for the GPG pinentry" },
		},
	);

	return result ?? { code: 1, verified: false };
}

async function ensureSigningKeyUnlocked(
	pi: ExtensionAPI,
	ctx: ExtensionContext,
	key: string | undefined,
): Promise<boolean> {
	if (await probeSigningKey(pi, key, ctx.cwd)) return true;

	if (!ctx.hasUI || ctx.mode !== "tui") {
		ctx.ui.notify("The GPG signing key is locked, and no interactive pinentry is available.", "error");
		return false;
	}

	const confirmed = await ctx.ui.confirm(
		"Unlock GPG signing key",
		"Pi needs to unlock the configured GPG key before it can create this signed Git commit.\n\n"
			+ "The password will be requested by GnuPG's pinentry, not by Pi.",
		{ blockedKind: "auth" },
	);
	if (!confirmed) {
		ctx.ui.notify("Signed commit cancelled: the GPG key was not unlocked.", "warning");
		return false;
	}

	let attempt = await unlockWithPinentry(ctx, key, ctx.cwd, false);
	if (attempt.code === 0 && (await probeSigningKey(pi, key, ctx.cwd))) return true;

	ctx.ui.notify(
		"The first GPG pinentry attempt failed. Refreshing the agent TTY and retrying once.",
		"warning",
	);
	attempt = await unlockWithPinentry(ctx, key, ctx.cwd, true);
	if (attempt.code === 0 && (await probeSigningKey(pi, key, ctx.cwd))) return true;

	ctx.ui.notify(
		"Unable to unlock the GPG signing key after two attempts; the signed commit was not executed.",
		"error",
	);
	return false;
}

export default function (pi: ExtensionAPI) {
	pi.on("tool_call", async (event, ctx) => {
		if (event.toolName !== "bash") return undefined;

		const command = String(event.input.command ?? "");
		if (!(await isSignedCommit(pi, command, ctx.cwd))) return undefined;

		const key = await configuredSigningKey(pi, command, ctx.cwd);
		if (await ensureSigningKeyUnlocked(pi, ctx, key)) return undefined;

		return {
			block: true,
			terminate: true,
			reason: "Signed Git commit blocked because the GPG signing key could not be unlocked.",
		};
	});
}
