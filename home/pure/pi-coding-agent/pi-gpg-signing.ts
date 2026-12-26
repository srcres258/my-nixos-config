import { spawn, spawnSync } from "node:child_process";
import {
	accessSync,
	chmodSync,
	closeSync,
	constants,
	mkdtempSync,
	openSync,
	readlinkSync,
	realpathSync,
	rmSync,
	statSync,
	symlinkSync,
	writeFileSync,
} from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const PROBE_TIMEOUT_MS = 5_000;
const PINENTRY_TIMEOUT_MS = 60_000;
const GPG_KEY = "user.signingkey";
const GPG_GUARD_PREFIX = "pi-gpg-guard-";

interface LiveTerminal {
	name: string;
	type: string;
}

interface UnlockAttempt {
	code: number;
	timedOut: boolean;
}

interface SigningRequest {
	key?: string;
	label: string;
}

interface GpgGuard {
	directory: string;
	commandPrefix: string;
}

const activeGuards = new Map<string, GpgGuard>();
let cachedGpgBinary: string | undefined;

function shellQuote(value: string): string {
	return `'${value.replace(/'/g, "'\\''")}'`;
}

function executableOnPath(name: string): string | undefined {
	for (const directory of (process.env.PATH || "").split(":")) {
		const candidate = join(directory || ".", name);
		try {
			accessSync(candidate, constants.X_OK);
			return realpathSync(candidate);
		} catch {
			// Try the next PATH entry.
		}
	}
	return undefined;
}

function gpgBinary(): string | undefined {
	cachedGpgBinary ??= executableOnPath("gpg");
	return cachedGpgBinary;
}

function hasGitCommand(command: string): boolean {
	return /(?:^|[;&|()\n])\s*(?:env\s+)?git(?:\s|$)/i.test(command);
}

function hasJjCommand(command: string): boolean {
	return /(?:^|[;&|()\n])\s*(?:env\s+)?jj(?:\s|$)/i.test(command);
}

function hasExplicitSigning(command: string): boolean {
	if (/(?:^|\s)(?:-S(?:[^\s;&|()]*)?|--gpg-sign(?:=[^\s;&|()]*)?|--signed(?:=(?:yes|if-asked))?)(?=\s|$)/i.test(command)) {
		return true;
	}

	// `git tag -s` and `git tag -u <key>` are tag-specific signing options.
	return /\bgit\s+tag\b[^;&|()\n]*(?:^|\s)-(?:s|u)(?=\s|$)/i.test(command);
}

function hasExplicitNoSigning(command: string): boolean {
	return /(?:^|\s)(?:--no-gpg-sign|--no-sign|--no-signed)(?=\s|$)/i.test(command);
}

function hasInlineSigningConfig(command: string): boolean {
	return /(?:^|\s)-c\s+commit\.gpgsign=true(?:\s|$)/i.test(command);
}

function optionValue(command: string, option: string): string | undefined {
	const pattern = new RegExp(`(?:^|\\s)--${option}(?:=|\\s+)([^\\s;&|()]+)`, "i");
	return command.match(pattern)?.[1];
}

function commandSigningKey(command: string): string | undefined {
	const longOption = command.match(/(?:^|\s)--gpg-sign=([^\s;&|()]+)/i);
	if (longOption?.[1]) return longOption[1];

	const shortOption = command.match(/(?:^|\s)-S([^\s;&|()]+)/i);
	if (shortOption?.[1]) return shortOption[1];

	return undefined;
}

function gitSubcommand(command: string): string | undefined {
	return command.match(
		/\bgit\s+(?:-[^\s;&|()]+(?:\s+[^\s;&|()]+)?\s+)*(commit|tag|merge|rebase|cherry-pick|revert|am|push)\b/i,
	)?.[1]?.toLowerCase();
}

function jjSubcommand(command: string): string | undefined {
	return command.match(
		/\bjj\s+(?:-R\s+[^\s;&|()]+|--repository\s+[^\s;&|()]+|--config(?:=|\s+)[^\s;&|()]+|--[^\s;&|()]+\s+)*\b(sign|commit|describe|new|merge|squash|split|rebase|restore|resolve|duplicate|parallelize|simplify-parents)\b/i,
	)?.[1]?.toLowerCase();
}

async function configValue(
	pi: ExtensionAPI,
	program: "git" | "jj",
	args: string[],
	cwd: string,
): Promise<string | undefined> {
	const result = await pi.exec(program, args, {
		cwd,
		timeout: 1_000,
		maxBuffer: 4_096,
	});
	const value = result.stdout.trim();
	return result.code === 0 && value ? value : undefined;
}

async function configuredGitSigningKey(
	pi: ExtensionAPI,
	command: string,
	cwd: string,
): Promise<string | undefined> {
	return commandSigningKey(command)
		?? await configValue(pi, "git", ["config", "--get", GPG_KEY], cwd);
}

function inlineJjGpgBackend(command: string): boolean {
	return /--config(?:=|\s+)['"]?signing\.backend\s*=\s*['"]?gpg(?:['"]|\s|$)/i.test(command);
}

function hasInlineJjSigningKey(command: string): boolean {
	return /(?:--sign-with|--key)(?:=|\s+)[^\s;&|()]+/i.test(command);
}

async function knownGitSigningRequest(
	pi: ExtensionAPI,
	command: string,
	cwd: string,
): Promise<SigningRequest | undefined> {
	if (!hasGitCommand(command) || hasExplicitNoSigning(command)) return undefined;

	const subcommand = gitSubcommand(command);
	if (!subcommand) return undefined;

	let signed = hasExplicitSigning(command) || hasInlineSigningConfig(command);
	if (!signed) {
		const configKey = {
			commit: "commit.gpgsign",
			tag: "tag.gpgSign",
			merge: "merge.gpgSign",
			rebase: "commit.gpgsign",
			"cherry-pick": "commit.gpgsign",
			revert: "commit.gpgsign",
			am: "commit.gpgsign",
			push: "push.gpgSign",
		}[subcommand];
		if (!configKey) return undefined;

		const configured = await configValue(pi, "git", ["config", "--get", configKey], cwd);
		signed = configured?.toLowerCase() === "true" || configured?.toLowerCase() === "if-asked";
	}

	if (!signed) return undefined;
	return {
		key: await configuredGitSigningKey(pi, command, cwd),
		label: `Git ${subcommand}`,
	};
}

async function knownJjSigningRequest(
	pi: ExtensionAPI,
	command: string,
	cwd: string,
): Promise<SigningRequest | undefined> {
	if (!hasJjCommand(command)) return undefined;

	const subcommand = jjSubcommand(command);
	if (!subcommand) return undefined;

	const backend = inlineJjGpgBackend(command)
		? "gpg"
		: await configValue(pi, "jj", ["config", "get", "signing.backend"], cwd);
	if (backend?.toLowerCase() !== "gpg") return undefined;

	const explicitSigning = subcommand === "sign" || hasInlineJjSigningKey(command);
	if (!explicitSigning) {
		const behavior = await configValue(pi, "jj", ["config", "get", "signing.behavior"], cwd);
		if (behavior?.toLowerCase() !== "own" && behavior?.toLowerCase() !== "force") return undefined;
	}

	return {
		key: optionValue(command, "key")
			?? optionValue(command, "sign-with")
			?? await configValue(pi, "jj", ["config", "get", "signing.key"], cwd),
		label: `Jujutsu ${subcommand}`,
	};
}

async function knownSigningRequest(
	pi: ExtensionAPI,
	command: string,
	cwd: string,
): Promise<SigningRequest | undefined> {
	return await knownGitSigningRequest(pi, command, cwd)
		?? await knownJjSigningRequest(pi, command, cwd);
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
	if (!process.stdin.isTTY || !process.stdout.isTTY || !process.stderr.isTTY) return undefined;

	try {
		const descriptors = [0, 1, 2].map((fd) => readlinkSync(`/proc/self/fd/${fd}`));
		const [stdinTty, stdoutTty, stderrTty] = descriptors;
		if (!stdinTty || stdinTty !== stdoutTty || stdinTty !== stderrTty) return undefined;
		if (stdinTty.includes("(deleted)") || !stdinTty.startsWith("/dev/")) return undefined;

		const stat = statSync(stdinTty);
		if (!stat.isCharacterDevice()) return undefined;
		accessSync(stdinTty, constants.R_OK | constants.W_OK);

		return { name: stdinTty, type: process.env.TERM || "xterm" };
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
		const binary = gpgBinary();
		if (!binary) {
			resolve({ code: 1, timedOut: false });
			return;
		}

		let settled = false;
		let timedOut = false;
		let killTimer: ReturnType<typeof setTimeout> | undefined;
		let timeoutTimer: ReturnType<typeof setTimeout> | undefined;
		let ttyFd: number;

		try {
			ttyFd = openSync(terminal.name, "r+");
		} catch {
			resolve({ code: 1, timedOut: false });
			return;
		}

		const finish = (code: number) => {
			if (settled) return;
			settled = true;
			if (timeoutTimer) clearTimeout(timeoutTimer);
			if (killTimer) clearTimeout(killTimer);
			closeSync(ttyFd);
			resolve({ code, timedOut });
		};

		let child: ReturnType<typeof spawn>;
		try {
			child = spawn(binary, args, {
				cwd,
				env,
				stdio: [ttyFd, ttyFd, ttyFd],
			});
		} catch {
			closeSync(ttyFd);
			resolve({ code: 1, timedOut: false });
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

async function unlockSigningKey(
	ctx: ExtensionContext,
	key: string | undefined,
	cwd: string,
): Promise<UnlockAttempt> {
	const terminal = liveTerminal();
	if (ctx.mode !== "tui" || !terminal) return { code: 1, timedOut: false };

	const result = await ctx.ui.custom<UnlockAttempt>(
		(tui, _theme, _keybindings, done) => {
			const env = { ...process.env, GPG_TTY: terminal.name, TERM: terminal.type };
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
				refreshAgentTty(env);
				const args = [
					"--ttyname", terminal.name,
					"--ttytype", terminal.type,
					"--pinentry-mode", "ask",
				];
				if (key) args.push("--local-user", key);
				args.push("--detach-sign", "--output", "/dev/null", "/dev/null");

				void runGpgWithPinentry(args, cwd, env, terminal)
					.then(complete)
					.catch(() => complete({ code: 1, timedOut: false }));
			} catch {
				complete({ code: 1, timedOut: false });
			}

			return { render: () => [], invalidate: () => {} };
		},
		{ blocked: { kind: "auth", message: "Waiting for the GPG pinentry" } },
	);

	return result ?? { code: 1, timedOut: false };
}

async function ensureSigningKeyUnlocked(
	pi: ExtensionAPI,
	ctx: ExtensionContext,
	request: SigningRequest,
): Promise<boolean> {
	if (await probeSigningKey(pi, request.key, ctx.cwd)) return true;

	if (!ctx.hasUI || ctx.mode !== "tui" || !liveTerminal()) {
		ctx.ui.notify(
			`${request.label} needs the GPG signing key, but this Pi session has no safe interactive TTY.`,
			"error",
		);
		return false;
	}

	const confirmed = await ctx.ui.confirm(
		"Unlock GPG signing key",
		`Pi needs to unlock the GPG key before it can execute this ${request.label} operation.\n\n`
			+ "The password will be requested by GnuPG's pinentry, not by Pi.",
		{ blockedKind: "auth" },
	);
	if (!confirmed) {
		ctx.ui.notify(`${request.label} cancelled: the GPG key was not unlocked.`, "warning");
		return false;
	}

	const attempt = await unlockSigningKey(ctx, request.key, ctx.cwd);
	if (attempt.code === 0 && (await probeSigningKey(pi, request.key, ctx.cwd))) return true;

	ctx.ui.notify(
		attempt.timedOut
			? `GPG pinentry timed out; the ${request.label} operation was not executed.`
			: `Unable to unlock the GPG key; the ${request.label} operation was not executed.`,
		"error",
	);
	return false;
}

function createGpgGuard(terminal: LiveTerminal | undefined): GpgGuard {
	const binary = gpgBinary();
	if (!binary) throw new Error("gpg is not available on PATH");

	const directory = mkdtempSync(join(tmpdir(), GPG_GUARD_PREFIX));
	const wrapper = join(directory, "gpg");
	const quotedBinary = shellQuote(binary);
	const script = `#!/bin/sh
set -eu
exec ${quotedBinary} --batch --no-tty --pinentry-mode cancel "$@" --batch --no-tty --pinentry-mode cancel
`;

	try {
		writeFileSync(wrapper, script, { mode: 0o700 });
		chmodSync(wrapper, 0o700);
		symlinkSync("gpg", join(directory, "gpg2"));
	} catch (error) {
		rmSync(directory, { recursive: true, force: true });
		throw error;
	}

	const prefix = [
		`export PATH=${shellQuote(directory)}:"$PATH"`,
		terminal ? `export GPG_TTY=${shellQuote(terminal.name)}` : undefined,
		`trap 'rm -rf -- ${shellQuote(directory)}' EXIT`,
	].filter((line): line is string => Boolean(line)).join("\n");

	return { directory, commandPrefix: prefix };
}

function blockForGpgFailure(ctx: ExtensionContext, reason: string) {
	ctx.ui.notify(reason, "error");
	return {
		block: true,
		terminate: true,
		reason,
	};
}

export default function (pi: ExtensionAPI) {
	pi.on("tool_execution_end", (event) => {
		const guard = activeGuards.get(event.toolCallId);
		if (!guard) return;
		activeGuards.delete(event.toolCallId);
		rmSync(guard.directory, { recursive: true, force: true });
	});

	pi.on("tool_call", async (event, ctx) => {
		if (event.toolName !== "bash") return undefined;

		const command = String(event.input.command ?? "");
		const request = await knownSigningRequest(pi, command, ctx.cwd);
		if (request && !(await ensureSigningKeyUnlocked(pi, ctx, request))) {
			return blockForGpgFailure(
				ctx,
				`Blocked ${request.label}: the GPG signing key could not be unlocked safely.`,
			);
		}

		let guard: GpgGuard;
		try {
			guard = createGpgGuard(liveTerminal());
		} catch (error) {
			return blockForGpgFailure(
				ctx,
				`Blocked command: could not install the fail-closed GPG guard (${String(error)}).`,
			);
		}

		activeGuards.set(event.toolCallId, guard);
		event.input.command = `${guard.commandPrefix}\n${command}`;
		return undefined;
	});
}
