// Adapted from @pi-sysadmin/prompt-buffet 0.2.0:
// https://github.com/dnv/prompt-buffet
// MIT License. Copyright (c) 2026 Dan Naumov; Copyright (c) 2026 SteelDynamite.
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.
// Use commands rather than a CustomEditor so pi-furry-partner owns the editor.
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { getAgentDir, type AgentEndEvent, type ExtensionAPI, type ExtensionContext } from "@earendil-works/pi-coding-agent";
import { wrapTextWithAnsi, type AutocompleteItem } from "@earendil-works/pi-tui";

const WIDGET = "suggestion-commands";
const CONFIG_PATH = join(getAgentDir(), "extensions", "suggestion-commands.json");
const DEFAULTS = { enabled: true, model: "default", maxChars: 50, maxTokens: 1024, maxSuggestions: 3 };
const MAX_CHARS = 50;
const PROMPT = `[SUGGESTION MODE: Predict what the user might naturally type next into pi.]
Use only the recent user and assistant conversation. Prefer continuing the active task; when relevant, offer a question about underlying mechanisms or a way to verify assumptions. Do not pad with weak options. Match the user's language (including Chinese and mixed Chinese/English). Each suggestion should be short and specific, at most {maxChars} Unicode characters and ideally one line. Never assume a decision or permission not given by the user; do not suggest sensitive actions, credentials, or unrequested work. If the assistant asked a question, plausible answers may be suggested. Return ONLY a JSON array of up to {maxCandidates} strings, most likely first, or [] if unclear. No markdown.`;

type Config = typeof DEFAULTS;

function loadConfig(): Config {
	let saved: unknown;
	try {
		saved = JSON.parse(readFileSync(CONFIG_PATH, "utf8"));
	} catch (error) {
		if ((error as NodeJS.ErrnoException).code === "ENOENT") return { ...DEFAULTS };
		throw error;
	}
	if (typeof saved !== "object" || saved === null || Array.isArray(saved)) throw new Error("expected a JSON object");
	const value = saved as Record<string, unknown>;
	return {
		enabled: typeof value.enabled === "boolean" ? value.enabled : DEFAULTS.enabled,
		model: typeof value.model === "string" && value.model.trim() ? value.model.trim() : DEFAULTS.model,
		maxChars: Number.isInteger(value.maxChars) && (value.maxChars as number) > 0
			? Math.min(value.maxChars as number, MAX_CHARS) : DEFAULTS.maxChars,
		maxTokens: Number.isInteger(value.maxTokens) && (value.maxTokens as number) > 0
			? value.maxTokens as number : DEFAULTS.maxTokens,
		maxSuggestions: Number.isInteger(value.maxSuggestions) && (value.maxSuggestions as number) >= 1 && (value.maxSuggestions as number) <= 6
			? value.maxSuggestions as number : DEFAULTS.maxSuggestions,
	};
}

// Use the compacted session projection after settlement, but send only recent
// user/assistant text from actual messages (not summaries, tool results, images,
// tool arguments, or reasoning).
function contextFor(messages: AgentEndEvent["messages"]): string {
	return messages
		.filter((message) => message.role === "user" || message.role === "assistant")
		.slice(-8)
		.map((message) => {
			const text = typeof message.content === "string" ? message.content : message.content
				.filter((part) => part.type === "text")
				.map((part) => part.text).join("\n");
			return `${message.role}: ${text.slice(0, 1200)}`;
		})
		.join("\n\n");
}

function parseSuggestions(message: string): string[] | undefined {
	const text = message.trim().replace(/^```(?:json)?\s*|\s*```$/g, "");
	const start = text.indexOf("[");
	const end = text.lastIndexOf("]");
	if (start < 0 || end < start) return;
	try {
		const array: unknown = JSON.parse(text.slice(start, end + 1));
		return Array.isArray(array) ? array.filter((item): item is string => typeof item === "string") : undefined;
	} catch {
		return;
	}
}

function sanitize(text: string, maxChars: number): string | undefined {
	const clean = text.trim().replace(/^['"“”‘’]+|['"“”‘’]+$/g, "").trim();
	if (!clean || /[\r\n*]/.test(clean) || /^[-•]\s/.test(clean)) return;
	// The upstream whitespace-based single-word check rejects natural Chinese.
	if (!/\p{Script=Han}/u.test(clean) && !clean.startsWith("/") && clean.split(/\s+/).length < 2 && !/^(yes|no|ok|sure|continue|stop)$/i.test(clean)) return;
	if (/^(done|nothing to suggest|no suggestion|api error:)/i.test(clean)) return;
	const chars = Array.from(clean);
	if (chars.length <= maxChars) return clean;
	if (maxChars === 1) return chars[0];
	return `${chars.slice(0, maxChars - 1).join("").trimEnd()}…`;
}

export default function suggestionCommands(pi: ExtensionAPI) {
	let suggestions: string[] = [];
	let generationId = 0;
	let abort: AbortController | undefined;

	function clear(ctx: ExtensionContext) {
		generationId++;
		abort?.abort();
		abort = undefined;
		suggestions = [];
		if (ctx.mode === "tui") ctx.ui.setWidget(WIDGET, undefined);
	}

	function show(ctx: ExtensionContext, items: string[]) {
		suggestions = items;
		ctx.ui.setWidget(WIDGET, (_tui, theme) => ({
			// Each candidate uses at most two terminal rows, even for CJK text.
			render: (width) => items.flatMap((item, i) =>
				wrapTextWithAnsi(theme.fg("dim", `${i + 1}. ${item}`), width).slice(0, 2)),
			invalidate() {},
		}), { placement: "aboveEditor" });
	}

	const select = async (args: string, ctx: ExtensionContext) => {
		if (ctx.mode !== "tui") return;
		const index = /^\d+$/.test(args.trim()) ? Number(args.trim()) : NaN;
		if (!Number.isSafeInteger(index) || index < 1 || index > suggestions.length) {
			ctx.ui.notify(`No suggestion at ${args.trim() || "?"}. Use /ss N (1-${suggestions.length}).`, "warning");
			return;
		}
		if (ctx.ui.getEditorText().trim()) {
			ctx.ui.notify("Editor is not empty; leaving your text untouched.", "warning");
			return;
		}
		const text = suggestions[index - 1];
		// Keep the widget visible so another /ss command can switch suggestions.
		ctx.ui.setEditorText(text); // Does not submit or authorize the suggestion.
	};
	const completions = (prefix: string): AutocompleteItem[] | null => {
		const items = suggestions.map((_, i) => ({ value: String(i + 1), label: String(i + 1) }))
			.filter((item) => item.value.startsWith(prefix));
		return items.length ? items : null;
	};
	for (const name of ["suggestion-select", "ss"]) {
		pi.registerCommand(name, { description: "Put suggestion N in the editor (does not send)", getArgumentCompletions: completions, handler: select });
	}
	pi.registerCommand("prompt-buffet", {
		description: "Toggle local prompt suggestions: /prompt-buffet on|off",
		handler: async (args, ctx) => {
			if (ctx.mode !== "tui") return;
			const enabled = args.trim() === "on" ? true : args.trim() === "off" ? false : undefined;
			if (enabled === undefined) {
				ctx.ui.notify("Usage: /prompt-buffet on|off", "info");
				return;
			}
			try {
				const raw = JSON.parse(readFileSync(CONFIG_PATH, "utf8")) as Record<string, unknown>;
				if (!raw || typeof raw !== "object" || Array.isArray(raw)) throw new Error("invalid config");
				writeFileSync(CONFIG_PATH, `${JSON.stringify({ ...raw, enabled }, null, 2)}\n`);
				if (!enabled) clear(ctx);
				ctx.ui.notify(`Prompt suggestions ${enabled ? "enabled" : "disabled"} (next turn).`, "info");
			} catch (error) {
				ctx.ui.notify(`Could not update suggestion config: ${String(error)}`, "warning");
			}
		},
	});

	pi.on("session_start", (_event, ctx) => { clear(ctx); });
	pi.on("agent_start", (_event, ctx) => { clear(ctx); });
	pi.on("input", (_event, ctx) => { clear(ctx); });
	pi.on("session_shutdown", (_event, ctx) => { clear(ctx); });
	pi.on("agent_settled", (event, ctx) => {
		if (ctx.mode !== "tui" || event.aborted) return;
		clear(ctx);
		let config: Config;
		try { config = loadConfig(); }
		catch (error) { ctx.ui.notify(`Invalid suggestion config: ${String(error)}`, "warning"); return; }
		if (!config.enabled || ctx.hasPendingMessages() || ctx.ui.getEditorText().trim()) return;
		const messages = ctx.sessionManager.buildSessionProjection().entries
			.filter(({ sourceEntry }) => sourceEntry.type === "message")
			.flatMap(({ messages }) => messages);
		const context = contextFor(messages);
		if (!context.trim()) return;
		const [provider, ...idParts] = config.model.split("/");
		const model = config.model === "default" ? ctx.model : ctx.modelRegistry.find(provider, idParts.join("/")) ?? ctx.model;
		if (!model) return;
		const id = generationId;
		const controller = new AbortController();
		abort = controller;
		ctx.ui.setWidget(WIDGET, ["Generating suggestions…"], { placement: "aboveEditor" });
		// Do not await: agent_end must not delay the main agent's completion.
		void (async () => {
			try {
				const response = await ctx.modelRegistry.streamSimple(model, {
					systemPrompt: PROMPT.replaceAll("{maxChars}", String(config.maxChars))
						.replaceAll("{maxCandidates}", String(config.maxSuggestions * 2)),
					messages: [{ role: "user", content: context, timestamp: Date.now() }],
				}, { maxTokens: config.maxTokens, reasoning: model.reasoning ? "minimal" : undefined, signal: controller.signal }).result();
				if (id !== generationId || controller.signal.aborted) return;
				if (ctx.hasPendingMessages() || ctx.ui.getEditorText().trim()) { clear(ctx); return; }
				if (response.stopReason !== "stop" && response.stopReason !== "length") {
					clear(ctx);
					ctx.ui.notify(`Suggestions unavailable (${response.stopReason}).`, "warning");
					return;
				}
				const text = response.content.filter((part) => part.type === "text").map((part) => part.text).join("");
				const parsed = parseSuggestions(text);
				const items = [...new Set((parsed ?? []).map((item) => sanitize(item, config.maxChars)).filter((item): item is string => !!item))]
					.slice(0, config.maxSuggestions);
				if (!items.length) {
					clear(ctx);
					if (parsed === undefined || parsed.length) {
						ctx.ui.notify(`Suggestions unavailable (invalid or unusable response; ${response.stopReason}).`, "warning");
					} else {
						ctx.ui.notify("Suggestion model returned no candidates.", "info");
					}
					return;
				}
				show(ctx, items);
			} catch {
				if (id === generationId) {
					clear(ctx);
					ctx.ui.notify("Suggestion request failed.", "warning");
				}
			}
		})();
	});
}
