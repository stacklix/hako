using System.Collections.Generic;
using System.Text.Json;

namespace Hako.Platform;

internal sealed partial class CodeWorkshop
{
    private static string CollaborationMode(JsonElement parameters)
    {
        var field = CodexJson.Field(parameters, "collaborationMode");
        if (field.ValueKind is JsonValueKind.Undefined or JsonValueKind.Null) return "";
        if (field.ValueKind != JsonValueKind.String || field.GetString() is not ("default" or "plan"))
            throw CodexJson.Invalid();
        return field.GetString()!;
    }

    private static string EffectiveCollaborationMode(WorkshopJob job) => job.CollaborationMode == "plan" ? "plan" : "default";

    private static void AddCollaborationMode(Dictionary<string, object> turnOptions, WorkshopJob job, JsonElement settings)
    {
        var model = job.Model.Length > 0 ? job.Model : CodexJson.Text(settings, "model");
        if (model.Length == 0) throw new WorkshopException("codex_model_unresolved", "Codex 未返回当前模型，尚未启动任务。请重新选择模型后发送。");
        var effort = job.ReasoningEffort.Length > 0 ? job.ReasoningEffort : CodexJson.Text(settings, "reasoningEffort");
        // Explicit default is required: omitting the mode can retain a preceding
        // native Plan turn on the same Codex thread. Null selects built-in mode
        // instructions, preserving the thread's own developer instructions.
        turnOptions["collaborationMode"] = new {
            mode = EffectiveCollaborationMode(job),
            settings = new { model, reasoning_effort = effort.Length > 0 ? effort : null, developer_instructions = (string?)null }
        };
    }
}
