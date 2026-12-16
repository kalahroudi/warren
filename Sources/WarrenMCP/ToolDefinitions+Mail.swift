// SPDX-License-Identifier: Apache-2.0

import MCP
import WarrenCore

/// The input schemas of the mail tools (spec 052).
extension ToolDefinitions {
    static func mailSchema(_ name: String) -> Value? {
        switch name {
        case "mail_list":
            schema([
                "site": string("Only this site's inbox (its id from list_sites). Omit for all mail."),
                "query": string("Mailpit search, such as `subject:welcome` or `to:ana@example.com`."),
                "limit": integer("How many messages. Default 20, at most 100."),
            ])
        case "mail_show":
            schema([
                "message": string("A message id from mail_list, or `latest`."),
                "view": enumeration(
                    ["summary", "text", "html", "headers", "source"],
                    "What to return. Default summary."
                ),
            ], required: ["message"])
        case "mail_links":
            schema([
                "message": string("A message id from mail_list, or `latest`."),
                "follow": .object(["type": "boolean", "description": "Follow redirects. Default false."]),
            ], required: ["message"])
        case "mail_html_check", "mail_spam":
            schema(["message": string("A message id from mail_list, or `latest`.")], required: ["message"])
        case "mail_release":
            schema([
                "message": string("The message id to send."),
                "to": .object([
                    "type": "array", "items": .object(["type": "string"]),
                    "description": "The addresses to send it to. The relay may allow only some.",
                ]),
            ], required: ["message", "to"])
        case "mail_share":
            schema([
                "messages": .object([
                    "type": "array", "items": .object(["type": "string"]),
                    "description": "Message ids to share. Omit and give site to share a whole inbox.",
                ]),
                "site": string("Share this site's whole inbox."),
                "expires": string("How long the link works: 30m, 12h or 7d. Default 24h, at most 30d."),
            ])
        case "mail_stop_share":
            schema(["share": string("A share id from mail_status.")], required: ["share"])
        case "mail_pop3":
            schema(["action": enumeration(["enable", "disable"], "Turn POP3 on or off.")], required: ["action"])
        default:
            nil
        }
    }
}
