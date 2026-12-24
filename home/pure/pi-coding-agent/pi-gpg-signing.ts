import { spawn, spawnSync } from "node:child_process";
import { accessSync, closeSync, constants, openSync, readlinkSync, statSync } from "node:fs";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const PROBE_TIMEOUT_MS = 5_000;
const PINENTRY_TIMEOUT_MS = 60_000;
const GPG_KEY = "user.signingkey";

interface LiveTerminal {
	name: string;
	type: string;
}

interface UnlockAttempt {
	code: number;
	verified: boolean;
	timedOut: boolean;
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

function liveTerminal(): LiveTerminal | undefined {
	if (!process.stdin.isTTY || !process.stdout.isTTY || !process.stderr.isTTY) {
		return undefined;
	}

	try {
		const descriptors = [0, 1, 2].map((fd) => readlinkSync(`/proc/self/fd/${fd}`));
		const [stdinTty, stdoutTty, stderrTty] = descriptors;
		if (!stdinTty || stdinTty !== stdoutTty || stdinTty !== stderrTty) return undefined;
		if (stdinTty.includes("(deleted)")) return undefined;
		if (!stdinTty.startsWith("/dev/")) return undefined;

		const stat = statSync(stdinTty);
		if (!stat.isCharacterDevice()) return undefined;
		accessSync(stdinTty, constants.R_OK | constants.W_OK);

		return {
			name: stdinTty,
			type: process.env.TERM || "xterm",
		};
	} catch {
		return undefined;
	}
}

function refreshAgentTty(env: NodeJS.ProcessEnv): void {
	spawnSync("gpg-connect-agent", ["updatestartuptty", "/bye"], {
		stdio: "ignore",
		env,
		timeout: 2_000,
	});
}

function runGpgWithPinentry(
	args: string[],
	cwd: string,
	env: NodeJS.ProcessEnv,
	terminal: LiveTerminal,
): Promise<UnlockAttempt> {
	return new Promise((resolve) => {
		let settled = false;
		let timedOut = false;
		let killTimer: ReturnType<typeof setTimeout> | undefined;
		let timeoutTimer: ReturnType<typeof setTimeout> | undefined;
		let ttyFd: number;

		try {
			ttyFd = openSync(terminal.name, "r+");
		} catch {
			resolve({ code: 1, verified: false, timedOut: false });
			return;
		}

		const finish = (code: number) => {
			if (settled) return;
			settled = true;
			if (timeoutTimer) clearTimeout(timeoutTimer);
			if (killTimer) clearTimeout(killTimer);
			closeSync(ttyFd);
			resolve({ code, verified: false, timedOut });
		};

		let child: ReturnType<typeof spawn>;
		try {
			child = spawn("gpg", args, {
				cwd,
				env,
				stdio: [ttyFd, ttyFd, ttyFd],
			});
		} catch {
			closeSync(ttyFd);
			resolve({ code: 1, verified: false, timedOut: false });
			return;
		}

		child.once("error", () => finish(1));
		child.once("close", (code) => finish(code ?? 1));

		timeoutTimer = setTimeout(() => {
			timedOut = true;
			child.kill("SIGTERM");
			killTimer = setTimeout(() => {
				if (!settled) child.kill("SIGKILL");
			}, 2_000);
		}, PINENTRY_TIMEOUT_MS);
	});
}

async function unlockWithPinentry(
	ctx: ExtensionContext,
	key: string | undefined,
	cwd: string,
	refreshTty: boolean,
): Promise<UnlockAttempt> {
	const terminal = liveTerminal();
	if (ctx.mode !== "tui" || !terminal) return { code: 1, verified: false, timedOut: false };

	const result = await ctx.ui.custom<UnlockAttempt>(
		(tui, _theme, _keybindings, done) => {
			const env = {
				...process.env,
				GPG_TTY: terminal.name,
				TERM: terminal.type,
			};
			let completed = false;

			const complete = (attempt: UnlockAttempt) => {
				if (completed) return;
				completed = true;
				try {
					tui.start();
					tui.requestRender(true);
				} finally {
					done(attempt);
				}
			};

			tui.stop();
			try {
				if (refreshTty) refreshAgentTty(env);

				const args = [
					"--ttyname", terminal.name,
					"--ttytype", terminal.type,
					"--pinentry-mode", "ask",
				];
				if (key) args.push("--local-user", key);
				args.push("--detach-sign", "--output", "/dev/null", "/dev/null");

				void runGpgWithPinentry(args, cwd, env, terminal)
					.then(complete)
					.catch(() => complete({ code: 1, verified: false, timedOut: false }));
			} catch {
				complete({ code: 1, verified: false, timedOut: false });
			}

			return { render: () => [], invalidate: () => {} };
		},
		{
			blocked: { kind: "auth", message: "Waiting for the GPG pinentry" },
		},
	);

	return result ?? { code: 1, verified: false, timedOut: false };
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

	if (!liveTerminal()) {
		ctx.ui.notify(
			"The current Pi session has no live controlling TTY; restart Pi from an active terminal before signing.",
			"error",
		);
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
		attempt.timedOut
			? "GPG pinentry timed out. Refreshing the agent TTY and retrying once."
			: "The first GPG pinentry attempt failed. Refreshing the agent TTY and retrying once.",
		"warning",
	);
	attempt = await unlockWithPinentry(ctx, key, ctx.cwd, true);
	if (attempt.code === 0 && (await probeSigningKey(pi, key, ctx.cwd))) return true;

	ctx.ui.notify(
		attempt.timedOut
			? "GPG pinentry timed out twice; the signed commit was not executed."
			: "Unable to unlock the GPG signing key after two attempts; the signed commit was not executed.",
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
