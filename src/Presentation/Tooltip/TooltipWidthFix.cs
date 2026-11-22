using System;
using System.Text;
using HarmonyLib;

namespace ItemDetails;

/// <summary>
/// 修正 tooltip 框宽：RichTextBuilder.Build 用「原始字符数」算框宽
/// （RichTextBuilder.cs:622：text.Split('\n').Max(s => s.Count(c => !char.IsControl(c)))），
/// 把 TMP 的富文本标签（&lt;pos=…&gt;、&lt;color=…&gt;、&lt;sprite…&gt;）也算进去；
/// 而 TMP 渲染这些标签是零宽的。于是标签越多、框越宽：三列用 &lt;pos&gt; 定位的成分表
/// 每行多出两个 12 字符的标签，框被撑大一大截，右侧留白就是这么来的。
///
/// 这里只改「框宽」的统计口径，不动折行：折行由 maxCharWidth×0.66 与 GetLength()
/// （本身已跳过标签）决定，保持原版行为。
/// 新宽 = 最长一行去掉标签后的可见字符数，即玩家实际看到的字符数。
///
/// 打 Build 的 postfix 而不是 get_recommendedWidth 的 postfix：后者只改返回值，
/// RichText.GetHashCode() 也读这个值，会让缓存比较带上修正后的宽度；改源头更干净。
/// </summary>
internal static class TooltipWidthFix
{

    /// <summary>RichText.recommendedWidth 的 backing field；postfix 里直接改写。</summary>
    private static System.Reflection.FieldInfo? _widthField;

    internal static void Install(PatchScope scope)
    {
        try
        {
            var build = AccessTools.Method(typeof(RichTextBuilder), nameof(RichTextBuilder.Build));
            if (build == null)
            {
                Log.Warn("TooltipWidthFix", "未找到 RichTextBuilder.Build，框宽修正跳过");
                return;
            }
            _widthField = AccessTools.Field(typeof(RichText), "<recommendedWidth>k__BackingField");
            if (_widthField == null)
            {
                Log.Warn("TooltipWidthFix", "未找到 recommendedWidth 的 backing field，框宽修正跳过");
                return;
            }
            scope.Patch(build, postfix: new HarmonyMethod(typeof(TooltipWidthFix), nameof(FixWidth)));
            Log.Msg("TooltipWidthFix: patched RichTextBuilder.Build");
        }
        catch (Exception ex)
        {
            Log.Error("TooltipWidthFix.Apply", ex);
        }
    }

    /// <summary>把 RichText 的框宽换成「最长一行去掉富文本标签后的可见字符数」。</summary>
    private static void FixWidth(RichText __result)
    {
        try
        {
            if (__result == null || _widthField == null) return;
            // 原版 Build 只有在文本含 '<'（富文本标签）时才会高估 recommendedWidth；无标签直接跳过 5 路扫描。
            if (!HasTag(__result.richTextForeground) && !HasTag(__result.richTextBackground)
                && !HasTag(__result.nakedText)
                && !HasTag(__result.richTextUnderline) && !HasTag(__result.richTextStrikethrough))
                return;

            int visible = Visible(__result);
            if (visible <= 0) return;
            int current = __result.recommendedWidth;
            // 只下调不上调：标签算多了才会偏宽，其它界面保持原版行为。
            if (visible < current) _widthField.SetValue(__result, visible);
        }
        catch (Exception ex) { Log.Warn("TooltipWidthFix.FixWidth", ex); }
    }

    private static bool HasTag(string? text) => !string.IsNullOrEmpty(text) && text!.IndexOf('<') >= 0;

    /// <summary>五路文本分别取可见宽度后取最大值：它们由 RichTextElement 分别渲染，框要同时容纳。</summary>
    private static int Visible(RichText text)
    {
        string? fg = text.richTextForeground;
        int max = VisibleWidth(fg);
        string? bg = text.richTextBackground;
        if (!string.IsNullOrEmpty(bg) && !ReferenceEquals(bg, fg))
            max = Math.Max(max, VisibleWidth(bg));
        string? naked = text.nakedText;
        if (!string.IsNullOrEmpty(naked) && !ReferenceEquals(naked, fg) && !ReferenceEquals(naked, bg))
            max = Math.Max(max, VisibleWidth(naked));
        string? ul = text.richTextUnderline;
        if (!string.IsNullOrEmpty(ul) && !ReferenceEquals(ul, fg))
            max = Math.Max(max, VisibleWidth(ul));
        string? st = text.richTextStrikethrough;
        if (!string.IsNullOrEmpty(st) && !ReferenceEquals(st, fg) && !ReferenceEquals(st, ul))
            max = Math.Max(max, VisibleWidth(st));
        return max;
    }

    /// <summary>
    /// <c>&lt;</c> 处若是富文本标签，返回其 <c>&gt;</c> 的下标，否则返回 -1。
    /// 只有「&lt; 后面跟字母或 /，且同一行内出现 &gt;」才算标签：文案里本来就有字面尖括号
    /// （水培机的「不足 1 天」在各语言写作 <c>&lt;1 day</c>），旧写法会把 &lt; 之后的整段文本
    /// ——包括以下所有行——都当标签吃掉，框宽只剩它前面的最长行。
    /// </summary>
    private static int TagEnd(string text, int start)
    {
        int i = start + 1;
        if (i >= text.Length) return -1;
        char first = text[i];
        if (!char.IsLetter(first) && first != '/') return -1;
        for (; i < text.Length; i++)
        {
            char c = text[i];
            if (c == '>') return i;
            if (c == '\n') return -1;
        }
        return -1;
    }

    /// <summary>去掉富文本标签，保留其余字符（含换行等控制字符）；标签判定与 <see cref="VisibleWidth"/> 同源，
    /// 字面尖括号（&lt;1 day、&lt;0.001）按普通字符保留，不会吃掉后续文本。</summary>
    internal static string StripTags(string? text)
    {
        if (string.IsNullOrEmpty(text)) return "";
        var sb = new StringBuilder(text!.Length);
        for (int i = 0; i < text.Length; i++)
        {
            char c = text[i];
            if (c == '<')
            {
                int end = TagEnd(text, i);
                if (end >= 0) { i = end; continue; }
            }
            sb.Append(c);
        }
        return sb.ToString();
    }

    /// <summary>逐行去掉 &lt;…&gt; 标签后取最大的可见字符数（控制字符不计）。</summary>
    internal static int VisibleWidth(string? text)
    {
        if (string.IsNullOrEmpty(text)) return 0;
        int longest = 0, current = 0;
        for (int i = 0; i < text!.Length; i++)
        {
            char c = text[i];
            if (c == '<')
            {
                int end = TagEnd(text, i);
                if (end >= 0) { i = end; continue; }   // 标签整体跳过；不是标签就按普通字符计
            }
            if (c == '\n') { if (current > longest) longest = current; current = 0; continue; }
            if (!char.IsControl(c)) current++;
        }
        return current > longest ? current : longest;
    }
}
