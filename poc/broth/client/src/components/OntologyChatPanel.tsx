import { useEffect, useRef, useState } from "react";
import { Button } from "@/components/ui/button";
import { Textarea } from "@/components/ui/textarea";
import { Badge } from "@/components/ui/badge";
import { ChangeProposalCard } from "./ChangeProposalCard";
import {
  useCreateConversation,
  useConversation,
  useSendMessage,
  useApproveProposal,
  useRejectProposal,
  useCloseConversation,
} from "../lib/queries";
import type {
  Message,
  MessageContentBlock,
  PendingProposal,
} from "../lib/types";

interface Props {
  ontologyId: string;
  groupId: string;
  onClose: () => void;
  onProposalChange?: (proposal: PendingProposal | null) => void;
  readOnly?: boolean;
  existingConversationId?: string | null;
}

function formatTokens(n: number): string {
  if (n >= 1000) return `${(n / 1000).toFixed(1)}K`;
  return String(n);
}

function ToolUseIndicator({ block }: { block: Extract<MessageContentBlock, { type: "tool_use" }> }) {
  const { name, input } = block;
  let detail = "";
  if (name === "search_documents" && typeof input.query === "string") {
    detail = `"${input.query}"`;
  } else if (name === "find_triples") {
    const parts = [input.subject, input.predicate, input.object]
      .filter(Boolean)
      .map((v) => String(v).split(/[#/]/).pop());
    detail = parts.join(" · ");
  } else if (name === "read_document" && typeof input.documentId === "string") {
    detail = "document";
  }
  const labels: Record<string, string> = {
    read_ttl: "Reading current TTL",
    find_triples: "Looking up triples",
    search_documents: "Searching documents",
    read_document: "Reading document",
    propose_changes: "Preparing proposed changes",
  };
  return (
    <div className="text-xs text-muted-foreground italic">
      · {labels[name] ?? name}
      {detail ? ` — ${detail}` : ""}
    </div>
  );
}

function MessageRow({ message }: { message: Message }) {
  if (message.role === "system") {
    const text = message.content
      .map((b) => (b.type === "text" ? b.text : ""))
      .join("");
    return (
      <div className="text-center">
        <span className="text-xs text-muted-foreground bg-muted rounded px-2 py-0.5">
          {text}
        </span>
      </div>
    );
  }

  const text = message.content
    .filter((b): b is Extract<MessageContentBlock, { type: "text" }> => b.type === "text")
    .map((b) => b.text)
    .join("\n")
    .trim();
  const toolUses = message.content.filter(
    (b): b is Extract<MessageContentBlock, { type: "tool_use" }> => b.type === "tool_use"
  );
  const isToolResult = message.content.some((b) => b.type === "tool_result");

  if (message.role === "user") {
    if (isToolResult) {
      return (
        <div className="text-xs text-muted-foreground italic">· Tool result received</div>
      );
    }
    return (
      <div className="flex justify-end">
        <div className="bg-primary text-primary-foreground rounded-lg px-3 py-2 text-sm max-w-[85%] whitespace-pre-wrap">
          {text}
        </div>
      </div>
    );
  }

  // assistant
  return (
    <div className="space-y-1">
      {text && (
        <div className="bg-muted rounded-lg px-3 py-2 text-sm max-w-[95%] whitespace-pre-wrap">
          {text}
        </div>
      )}
      {toolUses.map((b) => (
        <ToolUseIndicator key={b.id} block={b} />
      ))}
    </div>
  );
}

export function OntologyChatPanel({
  ontologyId,
  groupId,
  onClose,
  onProposalChange,
  readOnly,
  existingConversationId,
}: Props) {
  const [conversationId, setConversationId] = useState<string | null>(
    existingConversationId ?? null
  );
  const [input, setInput] = useState("");
  const createConversation = useCreateConversation();
  const scrollRef = useRef<HTMLDivElement>(null);

  // Create fresh conversation on mount for non-readOnly
  useEffect(() => {
    if (readOnly || conversationId) return;
    let cancelled = false;
    createConversation.mutate(ontologyId, {
      onSuccess: (snap) => {
        if (!cancelled) setConversationId(snap.conversation.id);
      },
    });
    return () => {
      cancelled = true;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [ontologyId, readOnly]);

  const sendMessage = useSendMessage(conversationId);
  const { data: snapshot } = useConversation(conversationId, {
    poll: sendMessage.isPending,
  });
  const approve = useApproveProposal(conversationId, { ontologyId, groupId });
  const reject = useRejectProposal(conversationId);
  const closeConversation = useCloseConversation();

  const proposal = snapshot?.pendingProposal ?? null;

  useEffect(() => {
    onProposalChange?.(proposal);
  }, [proposal, onProposalChange]);

  useEffect(() => {
    scrollRef.current?.scrollTo({ top: scrollRef.current.scrollHeight });
  }, [snapshot?.messages?.length, sendMessage.isPending]);

  function handleClose() {
    onProposalChange?.(null);
    if (conversationId && !readOnly) {
      closeConversation.mutate(conversationId);
    }
    onClose();
  }

  function handleSend() {
    const content = input.trim();
    if (!content || !conversationId || sendMessage.isPending) return;
    setInput("");
    sendMessage.mutate(content);
  }

  const conv = snapshot?.conversation;

  return (
    <div className="flex flex-col h-full border-l bg-card">
      <div className="flex items-center justify-between border-b px-3 py-2">
        <div>
          <div className="text-sm font-semibold">
            {readOnly ? "Conversation" : "Edit ontology"}
          </div>
          {conv && (
            <div className="mt-0.5 flex gap-1">
              <Badge variant="secondary" className="text-[10px]">
                {formatTokens(conv.inputTokens)} in
              </Badge>
              <Badge variant="secondary" className="text-[10px]">
                {formatTokens(conv.outputTokens)} out
              </Badge>
            </div>
          )}
        </div>
        <Button variant="ghost" size="sm" onClick={handleClose}>
          ✕
        </Button>
      </div>

      <div ref={scrollRef} className="flex-1 overflow-y-auto p-3 space-y-3">
        {!snapshot && !readOnly && (
          <div className="text-sm text-muted-foreground">
            Starting conversation…
          </div>
        )}
        {snapshot?.messages.length === 0 && !readOnly && (
          <div className="text-sm text-muted-foreground">
            Ask for a change. E.g. <em>"Add a Hotfix class under Release."</em>
          </div>
        )}
        {snapshot?.messages.map((m) => <MessageRow key={m.id} message={m} />)}
        {sendMessage.isPending && (
          <div className="text-xs text-muted-foreground italic">Thinking…</div>
        )}
      </div>

      {proposal && (
        <div className="border-t p-3">
          <ChangeProposalCard
            proposal={proposal}
            onApprove={() => approve.mutate()}
            onReject={() => reject.mutate()}
            isApplying={approve.isPending}
            isRejecting={reject.isPending}
            readOnly={readOnly}
          />
        </div>
      )}

      {!readOnly && (
        <div className="border-t p-3 flex gap-2">
          <Textarea
            value={input}
            onChange={(e) => setInput(e.target.value)}
            placeholder="Describe a change…"
            rows={2}
            className="resize-none text-sm"
            onKeyDown={(e) => {
              if (e.key === "Enter" && !e.shiftKey) {
                e.preventDefault();
                handleSend();
              }
            }}
            disabled={!conversationId || sendMessage.isPending}
          />
          <Button
            onClick={handleSend}
            disabled={
              !input.trim() || !conversationId || sendMessage.isPending
            }
          >
            Send
          </Button>
        </div>
      )}
    </div>
  );
}
