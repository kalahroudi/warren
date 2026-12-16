// SPDX-License-Identifier: Apache-2.0

import MCP
import WarrenCore

/// The MCP descriptions of Warren's tools: name and summary from `AgentTool.all`, plus each one's input schema.
enum ToolDefinitions {
    static func string(_ description: String) -> Value {
        .object(["type": "string", "description": .string(description)])
    }

    static func integer(_ description: String) -> Value {
        .object(["type": "integer", "description": .string(description)])
    }

    static func enumeration(_ values: [String], _ description: String) -> Value {
        .object(["type": "string", "enum": .array(values.map(Value.string)), "description": .string(description)])
    }

    static func schema(_ properties: [String: Value] = [:], required: [String] = []) -> Value {
        .object([
            "type": "object",
            "properties": .object(properties),
            "required": .array(required.map(Value.string)),
            "additionalProperties": false,
        ])
    }

    static let site = string("The site's id, as list_sites shows it.")
    static let service = string("The service's id, as list_services shows it (postgres-18, redis, ...).")
    static let lines = integer("How many lines, newest last. Default 60, at most 500.")

    static func inputSchema(_ name: String) -> Value {
        switch name {
        case "get_site", "start_site", "stop_site", "restart_site", "setup_site", "share_site", "stop_share":
            schema(["site": site], required: ["site"])
        case "site_logs":
            schema([
                "site": site,
                "process": string("A process beside the server (queue, scheduler, vite, ...). Omit for the server."),
                "lines": lines,
            ], required: ["site"])
        case "site_plan":
            schema(["site": string("A site's id, or the absolute path of a folder that is not a site yet.")],
                   required: ["site"])
        case "service_connection", "start_service", "stop_service":
            schema(["service": service], required: ["service"])
        case "service_logs":
            schema(["service": service, "lines": lines], required: ["service"])
        case "mail_list":
            schema([
                "site": string("Only this site's inbox (its id from list_sites). Omit for all mail."),
                "query": string("Mailpit search, such as `subject:welcome` or `to:ana@example.com`."),
                "limit": integer("How many messages. Default 20, at most 100."),
            ])
        case "mail_show":
            schema([
                "message": string("A message id from mail_list, or `latest`."),
                "view": enumeration(["summary", "text", "html", "headers", "source"], "What to return. Default summary."),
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
        case "create_site":
            schema([
                "name": string("The project's name; also its folder name and site id."),
                "template": string("A template id from list_templates."),
                "blank": enumeration(BlankKind.allCases.map(\.rawValue), "A blank project instead of a template."),
            ], required: ["name"])
        case "install_service":
            schema([
                "kind": enumeration(ServiceKind.allCases.map(\.rawValue), "Which service."),
                "line": string("A release line such as 17 or 8.4. Omit for the newest."),
            ], required: ["kind"])
        case "install_runtime":
            schema([
                "runtime": enumeration(RuntimeKind.allCases.map(\.rawValue), "Which runtime."),
                "version": string("A version such as 22 or 8.4.1. Omit for the latest."),
            ], required: ["runtime"])
        case "run_snippet":
            schema([
                "code": string("The snippet. PHP may start with <?php."),
                "language": enumeration(["php", "ts", "js"], "Omit to recognise it from the code."),
                "site": string("Run inside this site (its runtime, packages, booted Laravel app). Omit to run alone."),
                "timeout": integer("Seconds before the run is stopped. Default 30, at most 300."),
            ], required: ["code"])
        default:
            schema()
        }
    }

    static func tool(_ tool: AgentTool) -> Tool {
        let annotations = Tool.Annotations(
            title: nil,
            readOnlyHint: !tool.writes,
            destructiveHint: tool.writes ? ["stop_site", "stop_service", "stop_share", "restart_site", "mail_stop_share"]
                .contains(tool.name) : nil,
            idempotentHint: tool.writes ? nil : true,
            openWorldHint: ["share_site", "install_runtime", "install_service", "create_site", "mail_share", "mail_release"]
                .contains(tool.name)
        )
        var summary = tool.summary
        if tool.writes {
            summary += " The user may have to approve it in Warren; the call waits for the answer."
        }
        return Tool(
            name: tool.name,
            description: summary,
            inputSchema: inputSchema(tool.name),
            annotations: annotations
        )
    }

    static var all: [Tool] {
        AgentTool.all.map(tool)
    }
}
