using TMPro;
using UnityEngine;
using UnityEngine.UI;

namespace ItemDetails;

/// <summary>
/// 对话回看卡片：外观照搬游戏的顾客对话框——左上角名字标签，下面是正文气泡。
///
/// 来源（正式版场景 level1，均为 CanvasBack 的直接子节点，缩放相同）：
///   DialogUIManager.clientBubble     = _DialogueBubbleClient（Image + HorizontalLayoutGroup + ContentSizeFitter，子节点 DialogueTMP）
///   DialogUIManager.clientNameBubble = _DialogueClientNameBubble（同样结构，子节点 Text (TMP)），压在气泡左上角
///
/// 做法：第一次显示时把这两个节点克隆到同一画布下，只留图像、文字与排版组件——
/// 打字机、文本动画、音效、本地化、点击推进、StoreUI 全部拆掉，克隆体只是一张静态的画。
/// 气泡底图随顾客派系 / 气泡颜色换（DialogUIManager.SetClientBubbleColor），字体随语言换（TMPLocalizer），
/// 所以每次显示都从原物同步精灵、字体与缩放（含玩家设置的对话气泡缩放）。
///
/// 层级：CanvasBack 的排序只有 1，背包、窗口等画布（2–5）都压在它上面；卡片根节点另挂一个
/// overrideSorting 的子画布，排在 CustomUI 悬停提示（900）下面一位。子画布不加 GraphicRaycaster，
/// 图形也全部关掉 raycastTarget——卡片不挡射线，不会抢走顾客身上的悬停。
/// </summary>
internal sealed class CustomerHistoryCard
{
    /// <summary>紧贴 CustomUIManager 悬停提示（900）之下：别的悬停提示同时出现时仍在最上。</summary>
    private const int SortingOrder = 899;

    /// <summary>与 CustomUIManager.PositionTooltip 相同的鼠标偏移（屏幕像素）。</summary>
    private static readonly Vector2 MouseOffset = new(12f, -12f);

    /// <summary>DialogBubbleWidth.maxWidth 的源码默认值；场景里读不到组件时才用。</summary>
    private const float DefaultMaxWidth = 400f;

    private DialogUIManager? _source;
    private RectTransform? _root;
    private Canvas? _canvas;
    private RectTransform? _bubble;
    private RectTransform? _name;
    private Image? _bubbleImage;
    private Image? _nameImage;
    private TextMeshProUGUI? _bodyText;
    private TextMeshProUGUI? _nameText;
    private LayoutElement? _bodyLayout;
    private float _maxWidth = DefaultMaxWidth;
    private bool _unsupported;
    private string? _shownName;
    private string? _shownBody;

    // 卡片外框（名字标签与气泡的并集），根节点本地坐标、未乘根节点缩放。
    private Vector2 _boxMin;
    private Vector2 _boxMax;

    internal bool Visible => _root != null && _root.gameObject.activeSelf;

    /// <summary>显示或刷新卡片。对话管理器不在或克隆失败时返回 false，调用方退回共享 tooltip。</summary>
    internal bool TryShow(string name, string body)
    {
        var dm = DialogUIManager.Instance;
        if (dm == null || dm.clientBubble == null || dm.clientNameBubble == null) return false;

        // 换场景后对话管理器是新实例，旧克隆体随旧画布一起销毁了
        if (_root == null || !ReferenceEquals(dm, _source))
        {
            if (_unsupported) return false;
            Dispose();
            if (!Build(dm))
            {
                _unsupported = true;   // 结构对不上不会自己变好，别每轮都重建一遍
                return false;
            }
        }

        _root!.gameObject.SetActive(true);
        // 子画布的排序在激活后再设：未激活时写入的 overrideSorting 不保证生效
        if (!_canvas!.overrideSorting) _canvas.overrideSorting = true;
        if (_canvas.sortingOrder != SortingOrder) _canvas.sortingOrder = SortingOrder;

        bool restyled = Sync(dm);
        if (restyled || name != _shownName || body != _shownBody)
            Relayout(name, body);

        Follow();
        return true;
    }

    internal void Hide()
    {
        if (_root != null) _root.gameObject.SetActive(false);
    }

    internal void Dispose()
    {
        if (_root != null) Object.Destroy(_root.gameObject);
        _root = null;
        _canvas = null;
        _bubble = _name = null;
        _bubbleImage = _nameImage = null;
        _bodyText = _nameText = null;
        _bodyLayout = null;
        _source = null;
        _shownName = _shownBody = null;
    }

    /// <summary>跟着鼠标摆位置；规则同游戏的悬停提示：右下偏 12 像素，出界就往回收。</summary>
    internal void Follow()
    {
        if (_root == null || _canvas == null) return;
        if (_root.parent is not RectTransform parent) return;

        var rootCanvas = _canvas.rootCanvas;
        Camera? cam = rootCanvas.renderMode == RenderMode.ScreenSpaceOverlay ? null : rootCanvas.worldCamera;
        Vector2 screen = (Vector2)Input.mousePosition + MouseOffset;
        if (!RectTransformUtility.ScreenPointToLocalPointInRectangle(parent, screen, cam, out var point)) return;

        // 父节点就是对话框所在的整块画布；开了黑边时游戏会把它改挂到只画游戏区的相机上，
        // 所以按父节点的矩形收边就是按游戏区收边，不用另读 LetterboxManager。
        float k = _root.localScale.x;
        Rect area = parent.rect;
        float x = point.x - _boxMin.x * k;
        float y = point.y - _boxMax.y * k;
        x = Mathf.Max(Mathf.Min(x, area.xMax - _boxMax.x * k), area.xMin - _boxMin.x * k);
        y = Mathf.Min(Mathf.Max(y, area.yMin - _boxMin.y * k), area.yMax - _boxMax.y * k);
        _root.localPosition = new Vector3(x, y, 0f);
    }

    private bool Build(DialogUIManager dm)
    {
        var srcBubble = dm.clientBubble.transform as RectTransform;
        var srcName = dm.clientNameBubble.transform as RectTransform;
        if (srcBubble == null || srcName == null || srcBubble.parent is not RectTransform parent)
        {
            Log.Warn("CustomerHistory.Card", "对话框不在 RectTransform 画布下，退回悬停提示");
            return false;
        }

        // 根节点先保持未激活：克隆体在拆完组件之前不能醒，
        // 打字机、文本动画、StoreUI 的 Awake / OnEnable 都会动手脚。
        var go = new GameObject("ItemDetails_CustomerHistoryCard", typeof(RectTransform));
        go.SetActive(false);
        go.layer = srcBubble.gameObject.layer;
        var root = (RectTransform)go.transform;
        root.SetParent(parent, false);
        root.anchorMin = root.anchorMax = root.pivot = new Vector2(0.5f, 0.5f);
        root.sizeDelta = Vector2.zero;

        _canvas = go.AddComponent<Canvas>();
        var group = go.AddComponent<CanvasGroup>();
        group.blocksRaycasts = false;
        group.interactable = false;

        _root = root;
        _source = dm;

        // 先气泡后标签：与场景里的兄弟顺序一致，标签画在气泡上面
        _bubble = CloneVisual(srcBubble, root, "ItemDetails_HistoryBubble");
        _name = CloneVisual(srcName, root, "ItemDetails_HistoryName");

        _bubbleImage = _bubble.GetComponent<Image>();
        _nameImage = _name.GetComponent<Image>();
        _bodyText = _bubble.GetComponentInChildren<TextMeshProUGUI>(true);
        _nameText = _name.GetComponentInChildren<TextMeshProUGUI>(true);
        if (_bubbleImage == null || _nameImage == null || _bodyText == null || _nameText == null)
        {
            Log.Warn("CustomerHistory.Card", "对话框结构与预期不符，退回悬停提示");
            Dispose();
            return false;
        }

        _bodyLayout = _bodyText.GetComponent<LayoutElement>();
        var width = srcBubble.GetComponent<DialogBubbleWidth>();
        _maxWidth = width != null && width.maxWidth > 0f ? width.maxWidth : DefaultMaxWidth;

        // 气泡锚在根节点原点（自身轴心在左上角），标签按原物的相对位置摆：
        // 换算到气泡自身单位，射击模式、气泡缩放改的都是两者的整体位置与比例，相对关系不变。
        Place(_bubble, Vector2.zero, 1f);
        Vector3 offset = srcBubble.InverseTransformPoint(srcName.position);
        float ratio = srcBubble.lossyScale.x != 0f ? srcName.lossyScale.x / srcBubble.lossyScale.x : 1f;
        Place(_name, offset, ratio);
        return true;
    }

    private static RectTransform CloneVisual(RectTransform src, RectTransform parent, string name)
    {
        var copy = Object.Instantiate(src.gameObject, parent, false);
        copy.name = name;   // 不沿用原名，免得别人按名字 Find 到克隆体
        StripBehaviours(copy);
        copy.SetActive(true);   // 根节点仍未激活，这里只改自身标记，不会触发 Awake
        return (RectTransform)copy.transform;
    }

    /// <summary>
    /// 只留画面需要的组件。倒序删：RequireComponent 的被依赖方先挂上去，排在前面
    /// （TMPLocalizer 依赖 LocalizeStringEvent、打字机依赖文本动画）。
    /// </summary>
    private static void StripBehaviours(GameObject go)
    {
        foreach (var t in go.GetComponentsInChildren<Transform>(true))
        {
            var comps = t.GetComponents<Component>();
            for (int i = comps.Length - 1; i >= 0; i--)
            {
                var c = comps[i];
                if (c == null || Keep(c)) continue;   // null 是丢失脚本的空槽
                Object.DestroyImmediate(c);
            }
        }

        foreach (var g in go.GetComponentsInChildren<Graphic>(true))
            g.raycastTarget = false;

        foreach (var tmp in go.GetComponentsInChildren<TMP_Text>(true))
        {
            // 打字机做到一半被克隆时，可见范围可能停在中途
            tmp.maxVisibleCharacters = 99999;
            tmp.maxVisibleLines = 99999;
            tmp.firstVisibleCharacter = 0;
        }
    }

    private static bool Keep(Component c) =>
        c is Transform || c is CanvasRenderer || c is Graphic
        || c is LayoutGroup || c is ContentSizeFitter || c is LayoutElement
        || c is BaseMeshEffect || c is Mask || c is RectMask2D;

    private static void Place(RectTransform rt, Vector2 position, float scale)
    {
        rt.anchorMin = rt.anchorMax = new Vector2(0f, 1f);
        rt.anchoredPosition = position;
        rt.localScale = new Vector3(scale, scale, 1f);
        rt.localRotation = Quaternion.identity;
    }

    /// <summary>从原物同步底图、字体与缩放。返回 true 表示外观变了，需要重排。</summary>
    private bool Sync(DialogUIManager dm)
    {
        bool changed = false;
        changed |= CopySprite(dm.clientBubble.backgroundImage, _bubbleImage!);
        changed |= CopySprite(dm.clientNameBubbleImage, _nameImage!);
        changed |= CopyFont(dm.clientBubble.textfield, _bodyText!);
        changed |= CopyFont(dm.clientNameTMP, _nameText!);

        Vector3 scale = dm.clientBubble.transform.localScale;
        if (_root!.localScale != scale) _root.localScale = scale;
        return changed;
    }

    private static bool CopySprite(Image? from, Image to)
    {
        if (from == null || from.sprite == null || to.sprite == from.sprite) return false;
        to.sprite = from.sprite;
        return true;
    }

    private static bool CopyFont(TMP_Text? from, TMP_Text to)
    {
        if (from == null || from.font == null || to.font == from.font) return false;
        to.font = from.font;
        to.fontSharedMaterial = from.fontSharedMaterial;
        return true;
    }

    private void Relayout(string name, string body)
    {
        _nameText!.text = name;
        _bodyText!.text = body;
        _shownName = name;
        _shownBody = body;

        // 宽度规则同游戏的 DialogBubbleWidth：按文字实际宽度收，最宽不超过 maxWidth。
        // 克隆体不保留那个组件（它每帧 LateUpdate 重算），这里换文字时算一次即可。
        if (_bodyLayout != null)
            _bodyLayout.preferredWidth = Mathf.Min(_bodyText.GetPreferredValues(body, _maxWidth, 0f).x, _maxWidth);

        LayoutRebuilder.ForceRebuildLayoutImmediate(_bubble!);
        LayoutRebuilder.ForceRebuildLayoutImmediate(_name!);

        _boxMin = Vector2.Min(Corner(_bubble!, false), Corner(_name!, false));
        _boxMax = Vector2.Max(Corner(_bubble!, true), Corner(_name!, true));
    }

    /// <summary>子节点外框在根节点坐标里的角点（锚点都落在根节点原点）。</summary>
    private static Vector2 Corner(RectTransform rt, bool max)
    {
        Rect r = rt.rect;
        Vector2 local = max ? r.max : r.min;
        return rt.anchoredPosition + Vector2.Scale(local, rt.localScale);
    }
}
