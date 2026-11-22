using System;
using HarmonyLib;
using ItemDetails.Integration;
using Palette = RenderHandler.ColorPalette;

namespace ItemDetails;

/// <summary>
/// 电池物品自身的「能源状态」行：原版 <c>PowerHelper.CreatePowerSourceItemTooltip</c> 只写当前电量
/// 「(40/100kJ)」。散放在能量阵列旁的电池今晚同样会被充电（CreatePowerBlock 对相邻
/// power_source_item 直接 ChargeBattery），这里把充入量并进电量写成「(40+2/100kJ)」，
/// 与机器能量行、充能器同一套 +N 写法。
/// 没有充入时不接管，原版照常；自充电（breeder 电池）提示行原样保留。
/// </summary>
internal static class BatteryEnergyLine
{
    /// <summary>原版电池条固定 10 格，保持原样。</summary>
    private const int BarLength = 10;

    internal static void Install(PatchScope scope)
    {
        try
        {
            var target = AccessTools.Method(typeof(PowerHelper), nameof(PowerHelper.CreatePowerSourceItemTooltip),
                new[] { typeof(RichTextBuilder), typeof(GameItem) });
            if (target == null)
            {
                Log.Warn("BatteryEnergyLine.Apply", "未找到 PowerHelper.CreatePowerSourceItemTooltip，电池充入预告跳过");
                return;
            }
            // 与 SeedGenes 一样排在最后：别的模组的前缀先跑，我们再跳过原方法
            scope.Patch(target, prefix: new HarmonyMethod(typeof(BatteryEnergyLine), nameof(Prefix)) { priority = Priority.Last });
            Log.Msg("BatteryEnergyLine: patched CreatePowerSourceItemTooltip");
        }
        catch (Exception ex) { Log.Error("BatteryEnergyLine.Apply", ex); }
    }

    private static bool Prefix(RichTextBuilder builder, GameItem item)
    {
        try
        {
            if (!ModSettings.MachineBattery || builder == null || item == null) return true;
            // 转换器、超科技电池的能量标签恒为 0，一次性电池不充电：都交给原版
            if (!MachineInterior.IsPlainBattery(item)) return true;
            if (PowerHelper.IsDisposablePowerSource(item)) return true;
            int energy = GameRead.TagInt(item, "power_source_item_energy") ?? 0;
            int max = GameRead.TagInt(item, "power_source_item_max_energy") ?? 0;
            if (energy < 0) energy = 0;
            if (max < energy) max = energy;
            if (max <= 0) return true;
            int charge = MachineBatteryInfo.AdjacentArrayCharge(item, energy, max);
            if (charge <= 0) return true;
            Write(builder, item, energy, max, charge);
            return false;
        }
        catch (Exception ex)
        {
            Log.Warn("BatteryEnergyLine.Prefix", ex);
            return true;
        }
    }

    private static void Write(RichTextBuilder builder, GameItem item, int energy, int max, int charge)
    {
        var output = new TooltipSections.Writer(builder, item, "battery-energy", TooltipGroupIds.Machine);
        output.Field("energy", energy);
        output.Field("maxEnergy", max);
        output.Field("chargePerNight", charge);

        // 原版块首的空行与「能源状态」标题照旧
        output.AddLine(" ", Palette.None);
        output.AddLine(Mech("mech_power_energy_data", "Energy Status"), Palette.Cyan);

        string label = Mech("mech_power_energy_label", " -Energy: ");
        string tail = "(" + energy + "+" + charge + "/" + max + "kJ)";
        output.RequireWidth(ProgressBarStyle.WidthForLine(
            ProgressBarStyle.VisibleLength(label) + 1 + BarLength + 3 + ProgressBarStyle.VisibleLength(tail)));
        output.Direct(label, Palette.LightCyan);
        output.Direct(" ", Palette.LightCyan);
        var barLine = new TooltipLine("", (float)energy / max, BarLength, tail, Palette.LightCyan, Palette.VeryDarkCyan);
        // 今晚充入的「+N」画成灰色，与机器能量行同一写法；+N 已在规范文本里
        barLine = barLine.WithTailRender(MachineAdapters.RechargeTailRender(tail, charge));
        output.Direct(barLine);

        // 原版自充电行（breeder 电池）：读不到标签时不写，与原版 recharge==0 一致
        int self = GameRead.TagInt(item, "power_source_item_recharge") ?? 0;
        if (self != 0)
            output.AddLine(Mech("mech_power_self_recharge", "Self Recharging ({0})", self + "kJ"), Palette.Purple);
        output.Emit();
    }

    /// <summary>
    /// 原版 Mechanic 词条：与 MachineBatteryInfo.RequiredLabel 同样设防——离线宿主没有
    /// Unity 本地化运行时（GetLocalizedMechanic 会抛 ECall），词条缺失时返回键名；
    /// 两种情形都退回原版英文原文，不让整行改写因此失效。
    /// </summary>
    private static string Mech(string key, string english, params object[] args)
    {
        try
        {
            string text = args.Length == 0
                ? LocHelper.GetLocalizedMechanic(key)
                : LocHelper.GetLocalizedMechanic(key, args);
            if (!string.IsNullOrEmpty(text) && text != key) return text;
        }
        catch { }
        return args.Length == 0 ? english : string.Format(english, args);
    }
}
