# VORTEX Hardware-Adaptive Runtime Launcher (GPL-3.0-or-later)
# Generic Xbox Series (D3D12.X) runtime configurator for Windows 10/11.
# Zero game assets, zero trademarks, zero hardcoded personal paths.
[CmdletBinding()]
param(
    [switch]$ValidateOnly,
    [string]$ScreenshotDir = ''
)

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

$binDir     = $PSScriptRoot
$rootDir    = Split-Path -Parent $binDir
$dataDir    = Join-Path $rootDir 'data'
$logsDir    = Join-Path $rootDir 'logs'
$runnerPs1  = Join-Path $binDir 'vortex-launch.ps1'
$configPath = Join-Path $dataDir 'vortex-config.json'

if (-not (Test-Path -LiteralPath $runnerPs1)) {
    throw "Missing runner script: $runnerPs1"
}

# VORTEX signature Crimson studio palette — matte carbon surfaces + crisp rose-crimson accent.
# Synchronized with crates/larp-gpu/src/overlay/theme.rs.
$CrimsonTheme = @{
    BgBase        = '#0D0C0E'
    BgSidebar     = '#09080A'
    BgSurface     = '#151317'
    BgElevated    = '#1D1A20'
    BgHover       = '#27222B'
    BorderSubtle  = '#262129'
    BorderStrong  = '#3A313E'
    Accent        = '#F43F5E'
    AccentHover   = '#FB617A'
    AccentPressed = '#DC2647'
    AccentMuted   = '#2E141C'
    CtaText       = '#FFF7F8'
    TextPrimary   = '#F5F3F4'
    TextSecondary = '#A59BA1'
    TextMuted     = '#736A70'
    StatusOk      = '#4ADE80'
    StatusIdle    = '#574E54'
}

$script:BrushConv = New-Object System.Windows.Media.BrushConverter
function ConvertTo-Brush {
    param([string]$Hex)
    return $script:BrushConv.ConvertFromString($Hex)
}

function Get-DetectedHardware {
    try {
        $json = & $runnerPs1 -PrintHardwareJson 2>$null
        if ($json) {
            return ($json | ConvertFrom-Json)
        }
    } catch { }
    return [PSCustomObject]@{
        GpuName         = 'Unknown GPU'
        Vendor          = 'Generic'
        Arch            = 'Generic'
        VramGb          = 8
        CpuName         = 'Unknown CPU'
        Cores           = 6
        Threads         = [Environment]::ProcessorCount
        RamGb           = 16
        MonitorWidth    = 1920
        MonitorHeight   = 1080
        MonitorHz       = 60
        DetectedProfile = 'Safe-8GB'
    }
}

function Load-VortexConfig {
    $def = [ordered]@{
        TitleExe        = ''
        Theme           = 'crimson'
        Profile         = 'Auto'
        Console         = 'series-x'
        Resolution      = 'default'
        UpscalerScale   = 'ini'
        FrameRate       = '60'
        FrameGen        = 'ini'
        DisplayMode     = 'borderless'
        Overlay         = 'mini'
        StreamBudget    = 'auto'
        EvenPacing      = $true
        GpuUploadPool   = $true
        PreserveDcc     = $true
        AllowTearing    = $false
        ForceStereo     = $false
        ExtraArgs       = ''
    }
    if (Test-Path -LiteralPath $configPath) {
        try {
            $raw = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($k in @($def.Keys)) {
                if ($null -ne $raw.PSObject.Properties[$k]) {
                    $def[$k] = $raw.$k
                }
            }
        } catch { }
    }
    return $def
}

function Save-VortexConfig {
    param([hashtable]$Cfg)
    if (-not (Test-Path -LiteralPath $dataDir)) {
        New-Item -ItemType Directory -Force -Path $dataDir | Out-Null
    }
    $json = $Cfg | ConvertTo-Json -Depth 4
    [System.IO.File]::WriteAllText($configPath, $json, (New-Object System.Text.UTF8Encoding($false)))
}

$hw = Get-DetectedHardware
$cfg = Load-VortexConfig

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        xmlns:shell="clr-namespace:System.Windows.Shell;assembly=PresentationFramework"
        Title="VORTEX"
        Width="960" Height="640" MinWidth="860" MinHeight="580"
        WindowStyle="None" ResizeMode="CanResize"
        WindowStartupLocation="CenterScreen"
        Background="#0D0C0E"
        FontFamily="Segoe UI" FontSize="13"
        UseLayoutRounding="True" SnapsToDevicePixels="True"
        TextOptions.TextFormattingMode="Display"
        TextOptions.TextRenderingMode="ClearType">

    <shell:WindowChrome.WindowChrome>
        <shell:WindowChrome CaptionHeight="46" ResizeBorderThickness="6" GlassFrameThickness="0" CornerRadius="0" UseAeroCaptionButtons="False"/>
    </shell:WindowChrome.WindowChrome>

    <Window.Resources>
        <SolidColorBrush x:Key="BgBase"        Color="#0D0C0E"/>
        <SolidColorBrush x:Key="BgSidebar"     Color="#09080A"/>
        <SolidColorBrush x:Key="BgSurface"     Color="#151317"/>
        <SolidColorBrush x:Key="BgElevated"    Color="#1D1A20"/>
        <SolidColorBrush x:Key="BgHover"       Color="#27222B"/>
        <SolidColorBrush x:Key="BorderSubtle"  Color="#262129"/>
        <SolidColorBrush x:Key="BorderStrong"  Color="#3A313E"/>
        <SolidColorBrush x:Key="Accent"        Color="#F43F5E"/>
        <SolidColorBrush x:Key="AccentHover"   Color="#FB617A"/>
        <SolidColorBrush x:Key="AccentPressed" Color="#DC2647"/>
        <SolidColorBrush x:Key="AccentMuted"   Color="#2E141C"/>
        <SolidColorBrush x:Key="CtaText"       Color="#FFF7F8"/>
        <SolidColorBrush x:Key="TextPrimary"   Color="#F5F3F4"/>
        <SolidColorBrush x:Key="TextSecondary" Color="#A59BA1"/>
        <SolidColorBrush x:Key="TextMuted"     Color="#736A70"/>
        <SolidColorBrush x:Key="StatusOk"      Color="#4ADE80"/>
        <SolidColorBrush x:Key="StatusIdle"    Color="#574E54"/>

        <!-- Global Typography -->
        <Style TargetType="TextBlock">
            <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
        </Style>

        <Style x:Key="PageTitle" TargetType="TextBlock">
            <Setter Property="FontSize" Value="21"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
        </Style>

        <Style x:Key="PageSub" TargetType="TextBlock">
            <Setter Property="FontSize" Value="12.5"/>
            <Setter Property="Foreground" Value="{DynamicResource TextSecondary}"/>
            <Setter Property="Margin" Value="0,4,0,0"/>
        </Style>

        <Style x:Key="GroupHeader" TargetType="TextBlock">
            <Setter Property="FontSize" Value="11"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Foreground" Value="{DynamicResource TextMuted}"/>
            <Setter Property="Margin" Value="0,0,0,10"/>
        </Style>

        <Style x:Key="RowTitle" TargetType="TextBlock">
            <Setter Property="FontSize" Value="13.5"/>
            <Setter Property="FontWeight" Value="Medium"/>
            <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
        </Style>

        <Style x:Key="RowDesc" TargetType="TextBlock">
            <Setter Property="FontSize" Value="11.5"/>
            <Setter Property="Foreground" Value="{DynamicResource TextMuted}"/>
            <Setter Property="Margin" Value="0,2,0,0"/>
            <Setter Property="TextWrapping" Value="Wrap"/>
        </Style>

        <Style x:Key="FieldLabel" TargetType="TextBlock">
            <Setter Property="FontSize" Value="11.5"/>
            <Setter Property="FontWeight" Value="Medium"/>
            <Setter Property="Foreground" Value="{DynamicResource TextSecondary}"/>
            <Setter Property="Margin" Value="0,0,0,6"/>
        </Style>

        <!-- Custom Dark Slim ScrollBar -->
        <Style TargetType="ScrollBar">
            <Setter Property="Width" Value="7"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ScrollBar">
                        <Grid Background="Transparent" Margin="1,4">
                            <Track x:Name="PART_Track" IsDirectionReversed="True">
                                <Track.Thumb>
                                    <Thumb>
                                        <Thumb.Template>
                                            <ControlTemplate TargetType="Thumb">
                                                <Border x:Name="ThumbBar" Background="{DynamicResource BorderStrong}" CornerRadius="3" Opacity="0.7"/>
                                                <ControlTemplate.Triggers>
                                                    <Trigger Property="IsMouseOver" Value="True">
                                                        <Setter TargetName="ThumbBar" Property="Opacity" Value="1"/>
                                                        <Setter TargetName="ThumbBar" Property="Background" Value="{DynamicResource TextMuted}"/>
                                                    </Trigger>
                                                </ControlTemplate.Triggers>
                                            </ControlTemplate>
                                        </Thumb.Template>
                                    </Thumb>
                                </Track.Thumb>
                            </Track>
                        </Grid>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Window Caption Buttons -->
        <Style x:Key="ChromeBtn" TargetType="Button">
            <Setter Property="Width" Value="36"/>
            <Setter Property="Height" Value="30"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="{DynamicResource TextSecondary}"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="shell:WindowChrome.IsHitTestVisibleInChrome" Value="True"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bg" Background="{TemplateBinding Background}" CornerRadius="5">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bg" Property="Background" Value="{DynamicResource BgHover}"/>
                                <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style x:Key="ChromeCloseBtn" TargetType="Button" BasedOn="{StaticResource ChromeBtn}">
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bg" Background="{TemplateBinding Background}" CornerRadius="5">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bg" Property="Background" Value="#DC2626"/>
                                <Setter Property="Foreground" Value="#FFFFFF"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Sidebar Navigation Button -->
        <Style x:Key="NavBtn" TargetType="Button">
            <Setter Property="Height" Value="38"/>
            <Setter Property="Margin" Value="0,0,0,4"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="{DynamicResource TextSecondary}"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="HorizontalContentAlignment" Value="Left"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="6" Padding="10,0">
                            <Grid>
                                <Border x:Name="Bar" Width="3" Height="16" CornerRadius="1.5"
                                        HorizontalAlignment="Left" VerticalAlignment="Center"
                                        Background="{DynamicResource Accent}" Visibility="Collapsed" Margin="-10,0,0,0"/>
                                <ContentPresenter VerticalAlignment="Center"/>
                            </Grid>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="Tag" Value="Active">
                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource BgElevated}"/>
                                <Setter TargetName="Bar" Property="Visibility" Value="Visible"/>
                                <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
                                <Setter Property="FontWeight" Value="SemiBold"/>
                            </Trigger>
                            <MultiTrigger>
                                <MultiTrigger.Conditions>
                                    <Condition Property="IsMouseOver" Value="True"/>
                                    <Condition Property="Tag" Value="Inactive"/>
                                </MultiTrigger.Conditions>
                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource BgSurface}"/>
                                <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
                            </MultiTrigger>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource Accent}"/>
                                <Setter TargetName="Bd" Property="BorderThickness" Value="1"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- TextBox with clean focus ring -->
        <Style TargetType="TextBox">
            <Setter Property="Height" Value="34"/>
            <Setter Property="Background" Value="{DynamicResource BgSurface}"/>
            <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource BorderSubtle}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="10,0"/>
            <Setter Property="VerticalContentAlignment" Value="Center"/>
            <Setter Property="CaretBrush" Value="{DynamicResource Accent}"/>
            <Setter Property="SelectionBrush" Value="{DynamicResource AccentMuted}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="TextBox">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="6">
                            <ScrollViewer x:Name="PART_ContentHost" Margin="2,0" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource BorderStrong}"/>
                            </Trigger>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource Accent}"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Refined ComboBox with hover + focus states -->
        <Style TargetType="ComboBox">
            <Setter Property="Height" Value="34"/>
            <Setter Property="Background" Value="{DynamicResource BgSurface}"/>
            <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource BorderSubtle}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ComboBox">
                        <Grid>
                            <ToggleButton x:Name="ToggleButton" Focusable="False" ClickMode="Press"
                                          IsChecked="{Binding Path=IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}">
                                <ToggleButton.Template>
                                    <ControlTemplate TargetType="ToggleButton">
                                        <Border x:Name="Bd" Background="{DynamicResource BgSurface}"
                                                BorderBrush="{DynamicResource BorderSubtle}"
                                                BorderThickness="1" CornerRadius="6">
                                            <Grid>
                                                <Grid.ColumnDefinitions>
                                                    <ColumnDefinition Width="*"/>
                                                    <ColumnDefinition Width="28"/>
                                                </Grid.ColumnDefinitions>
                                                <Path Grid.Column="1" HorizontalAlignment="Center" VerticalAlignment="Center"
                                                      Data="M 0 0 L 4 4 L 8 0" Stroke="{DynamicResource TextSecondary}"
                                                      StrokeThickness="1.5" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
                                            </Grid>
                                        </Border>
                                        <ControlTemplate.Triggers>
                                            <Trigger Property="IsMouseOver" Value="True">
                                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource BgElevated}"/>
                                                <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource BorderStrong}"/>
                                            </Trigger>
                                            <Trigger Property="IsChecked" Value="True">
                                                <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource Accent}"/>
                                            </Trigger>
                                        </ControlTemplate.Triggers>
                                    </ControlTemplate>
                                </ToggleButton.Template>
                            </ToggleButton>
                            <ContentPresenter x:Name="ContentSite" IsHitTestVisible="False"
                                              Content="{TemplateBinding SelectionBoxItem}"
                                              ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}"
                                              Margin="11,0,28,0" VerticalAlignment="Center" HorizontalAlignment="Left"/>
                            <Popup x:Name="Popup" Placement="Bottom" VerticalOffset="4"
                                   IsOpen="{TemplateBinding IsDropDownOpen}"
                                   AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
                                <Grid MinWidth="{TemplateBinding ActualWidth}" MaxHeight="240">
                                    <Border Background="{DynamicResource BgElevated}"
                                            BorderBrush="{DynamicResource BorderStrong}" BorderThickness="1"
                                            CornerRadius="6" Padding="4">
                                        <ScrollViewer SnapsToDevicePixels="True">
                                            <StackPanel IsItemsHost="True"/>
                                        </ScrollViewer>
                                    </Border>
                                </Grid>
                            </Popup>
                        </Grid>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="ComboBoxItem">
            <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Padding" Value="9,6"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ComboBoxItem">
                        <Border x:Name="ItemBd" Background="{TemplateBinding Background}" CornerRadius="4" Padding="{TemplateBinding Padding}">
                            <ContentPresenter/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsHighlighted" Value="True">
                                <Setter TargetName="ItemBd" Property="Background" Value="{DynamicResource BgHover}"/>
                            </Trigger>
                            <Trigger Property="IsSelected" Value="True">
                                <Setter TargetName="ItemBd" Property="Background" Value="{DynamicResource AccentMuted}"/>
                                <Setter Property="Foreground" Value="{DynamicResource Accent}"/>
                                <Setter Property="FontWeight" Value="SemiBold"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Modern Pill Toggle Switch (replaces default WPF CheckBox) -->
        <Style x:Key="PillToggle" TargetType="CheckBox">
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="CheckBox">
                        <Border x:Name="FocusRing" Padding="2" CornerRadius="14" BorderThickness="1" BorderBrush="Transparent">
                            <Border x:Name="Track" Width="40" Height="22" CornerRadius="11"
                                    Background="{DynamicResource BgElevated}" BorderBrush="{DynamicResource BorderStrong}" BorderThickness="1">
                                <Ellipse x:Name="Knob" Width="16" Height="16" Fill="{DynamicResource TextSecondary}"
                                         HorizontalAlignment="Left" Margin="2,0,0,0" VerticalAlignment="Center"/>
                            </Border>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsChecked" Value="True">
                                <Setter TargetName="Track" Property="Background" Value="{DynamicResource Accent}"/>
                                <Setter TargetName="Track" Property="BorderBrush" Value="{DynamicResource Accent}"/>
                                <Setter TargetName="Knob" Property="HorizontalAlignment" Value="Right"/>
                                <Setter TargetName="Knob" Property="Margin" Value="0,0,2,0"/>
                                <Setter TargetName="Knob" Property="Fill" Value="{DynamicResource CtaText}"/>
                            </Trigger>
                            <MultiTrigger>
                                <MultiTrigger.Conditions>
                                    <Condition Property="IsMouseOver" Value="True"/>
                                    <Condition Property="IsChecked" Value="False"/>
                                </MultiTrigger.Conditions>
                                <Setter TargetName="Track" Property="Background" Value="{DynamicResource BgHover}"/>
                                <Setter TargetName="Knob" Property="Fill" Value="{DynamicResource TextPrimary}"/>
                            </MultiTrigger>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="FocusRing" Property="BorderBrush" Value="{DynamicResource Accent}"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Segmented Control Option Button -->
        <Style x:Key="SegBtn" TargetType="Button">
            <Setter Property="Height" Value="28"/>
            <Setter Property="Padding" Value="14,0"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Foreground" Value="{DynamicResource TextSecondary}"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="FontSize" Value="12.5"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="5" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="Tag" Value="Active">
                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource BgElevated}"/>
                                <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
                                <Setter Property="FontWeight" Value="SemiBold"/>
                            </Trigger>
                            <MultiTrigger>
                                <MultiTrigger.Conditions>
                                    <Condition Property="IsMouseOver" Value="True"/>
                                    <Condition Property="Tag" Value="Inactive"/>
                                </MultiTrigger.Conditions>
                                <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
                            </MultiTrigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Secondary Action Button -->
        <Style x:Key="SecondaryBtn" TargetType="Button">
            <Setter Property="Height" Value="34"/>
            <Setter Property="Padding" Value="14,0"/>
            <Setter Property="Background" Value="{DynamicResource BgElevated}"/>
            <Setter Property="Foreground" Value="{DynamicResource TextPrimary}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource BorderStrong}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="FontWeight" Value="Medium"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="6" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource BgHover}"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource BgSurface}"/>
                            </Trigger>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource Accent}"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Primary Launch CTA Button -->
        <Style x:Key="PrimaryBtn" TargetType="Button">
            <Setter Property="Height" Value="38"/>
            <Setter Property="Padding" Value="24,0"/>
            <Setter Property="Background" Value="{DynamicResource Accent}"/>
            <Setter Property="Foreground" Value="{DynamicResource CtaText}"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="FontSize" Value="13.5"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource AccentHover}"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="{DynamicResource AccentPressed}"/>
                            </Trigger>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource TextPrimary}"/>
                                <Setter TargetName="Bd" Property="BorderThickness" Value="1.5"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Subtle Settings Row Divider -->
        <Style x:Key="SettingRow" TargetType="Border">
            <Setter Property="BorderBrush" Value="{DynamicResource BorderSubtle}"/>
            <Setter Property="BorderThickness" Value="0,0,0,1"/>
            <Setter Property="Padding" Value="0,12"/>
        </Style>
    </Window.Resources>

    <!-- Outer 1px frame border for frameless window crispness -->
    <Border Background="{DynamicResource BgBase}" BorderBrush="{DynamicResource BorderSubtle}" BorderThickness="1">
        <Grid>
            <Grid.RowDefinitions>
                <RowDefinition Height="46"/>
                <RowDefinition Height="*"/>
            </Grid.RowDefinitions>

            <!-- Custom Frameless Title Bar -->
            <Border Grid.Row="0" Background="{DynamicResource BgSidebar}" BorderBrush="{DynamicResource BorderSubtle}" BorderThickness="0,0,0,1" Padding="16,0,10,0">
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>

                    <!-- Brand Mark -->
                    <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center">
                        <Viewbox Width="18" Height="18" Margin="0,0,9,0">
                            <Canvas Width="24" Height="24">
                                <Path Data="M 3 5 L 12 20 L 21 5 L 17.4 5 L 12 14.2 L 6.6 5 Z" Fill="{DynamicResource Accent}"/>
                                <Path Data="M 9.2 5 L 12 9.8 L 14.8 5 Z" Fill="{DynamicResource TextPrimary}" Opacity="0.85"/>
                            </Canvas>
                        </Viewbox>
                        <TextBlock Text="VORTEX" FontSize="14" FontWeight="SemiBold" Foreground="{DynamicResource TextPrimary}" VerticalAlignment="Center"/>
                        <Border Background="{DynamicResource BgElevated}" CornerRadius="4" Padding="6,2" Margin="9,0,0,0" VerticalAlignment="Center">
                            <TextBlock Text="v1.0" FontSize="10.5" FontFamily="Consolas" Foreground="{DynamicResource TextSecondary}"/>
                        </Border>
                    </StackPanel>

                    <!-- Window Controls -->
                    <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                        <Button x:Name="BtnMin" Style="{StaticResource ChromeBtn}" ToolTip="Minimize">
                            <Path Data="M 0 0 L 10 0" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.3"/>
                        </Button>
                        <Button x:Name="BtnClose" Style="{StaticResource ChromeCloseBtn}" ToolTip="Close">
                            <Path Data="M 0 0 L 9 9 M 9 0 L 0 9" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.3"/>
                        </Button>
                    </StackPanel>
                </Grid>
            </Border>

            <!-- Main 2-Pane Studio Body -->
            <Grid Grid.Row="1">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="224"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>

                <!-- Left Navigation & System Rail -->
                <Border Grid.Column="0" Background="{DynamicResource BgSidebar}" BorderBrush="{DynamicResource BorderSubtle}" BorderThickness="0,0,1,0" Padding="14,18,14,14">
                    <Grid>
                        <Grid.RowDefinitions>
                            <RowDefinition Height="*"/>
                            <RowDefinition Height="Auto"/>
                        </Grid.RowDefinitions>

                        <StackPanel Grid.Row="0">
                            <TextBlock Text="WORKSPACE" Style="{StaticResource GroupHeader}" Margin="8,0,0,8"/>

                            <Button x:Name="NavLaunch" Style="{StaticResource NavBtn}" Tag="Active">
                                <StackPanel Orientation="Horizontal">
                                    <Path Data="M 3 2 L 12 7.5 L 3 13 Z" Width="14" Height="14" Stretch="Uniform" Margin="0,0,10,0"
                                          Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}"/>
                                    <TextBlock Text="Launch" Foreground="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}"/>
                                </StackPanel>
                            </Button>

                            <Button x:Name="NavGraphics" Style="{StaticResource NavBtn}" Tag="Inactive">
                                <StackPanel Orientation="Horizontal">
                                    <Path Data="M 1 2 L 13 2 L 13 10 L 1 10 Z M 5 13 L 9 13 M 7 10 L 7 13" Width="14" Height="14" Stretch="Uniform" Margin="0,0,10,0"
                                          Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.4"/>
                                    <TextBlock Text="Graphics" Foreground="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}"/>
                                </StackPanel>
                            </Button>

                            <Button x:Name="NavEngine" Style="{StaticResource NavBtn}" Tag="Inactive">
                                <StackPanel Orientation="Horizontal">
                                    <Path Data="M 2 4 L 12 4 M 2 10 L 12 10 M 5 2 L 5 6 M 9 8 L 9 12" Width="14" Height="14" Stretch="Uniform" Margin="0,0,10,0"
                                          Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.4"/>
                                    <TextBlock Text="Engine" Foreground="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}"/>
                                </StackPanel>
                            </Button>

                            <Button x:Name="NavModules" Style="{StaticResource NavBtn}" Tag="Inactive">
                                <StackPanel Orientation="Horizontal">
                                    <Path Data="M 7 1 L 13 4.5 L 13 10.5 L 7 14 L 1 10.5 L 1 4.5 Z" Width="14" Height="14" Stretch="Uniform" Margin="0,0,10,0"
                                          Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.3"/>
                                    <TextBlock Text="Modules" Foreground="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}"/>
                                </StackPanel>
                            </Button>
                        </StackPanel>

                        <!-- Compact Hardware Telemetry Anchor -->
                        <Border Grid.Row="1" Background="{DynamicResource BgSurface}" BorderBrush="{DynamicResource BorderSubtle}" BorderThickness="1" CornerRadius="8" Padding="12,11">
                            <StackPanel>
                                <Grid Margin="0,0,0,7">
                                    <TextBlock Text="THIS PC" FontSize="10.5" FontWeight="SemiBold" Foreground="{DynamicResource TextMuted}"/>
                                    <TextBlock x:Name="TxtSideProfile" Text="AMD-RDNA2" FontSize="10.5" FontFamily="Consolas" FontWeight="SemiBold"
                                               Foreground="{DynamicResource Accent}" HorizontalAlignment="Right"/>
                                </Grid>
                                <TextBlock x:Name="TxtSideGpu" Text="Radeon RX 6800 XT" FontSize="12" FontWeight="Medium" TextTrimming="CharacterEllipsis"/>
                                <TextBlock x:Name="TxtSideSpecs" Text="16 GB VRAM · 16 GB RAM" FontSize="11" Foreground="{DynamicResource TextSecondary}" Margin="0,3,0,0"/>
                                <TextBlock x:Name="TxtSideCpuDisplay" Text="6C/12T · 1920x1080 180Hz" FontSize="11" Foreground="{DynamicResource TextMuted}" Margin="0,2,0,0"/>
                            </StackPanel>
                        </Border>
                    </Grid>
                </Border>

                <!-- Right Content Stage + Docked Action Footer -->
                <Grid Grid.Column="1" Background="{DynamicResource BgBase}">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="*"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>

                    <ScrollViewer Grid.Row="0" VerticalScrollBarVisibility="Auto" Padding="30,24,30,16">
                        <Grid>
                            <!-- ==================== PAGE 1: LAUNCH ==================== -->
                            <StackPanel x:Name="PageLaunch" Visibility="Visible">
                                <TextBlock Text="Launch runtime" Style="{StaticResource PageTitle}"/>
                                <TextBlock x:Name="TxtLaunchSub" Style="{StaticResource PageSub}"
                                           Text="Select an Xbox Series executable. Hardware budgets and thread priorities scale automatically."/>

                                <!-- Title Executable -->
                                <StackPanel Margin="0,22,0,0">
                                    <TextBlock Text="TITLE EXECUTABLE" Style="{StaticResource GroupHeader}"/>
                                    <Grid>
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="*"/>
                                            <ColumnDefinition Width="10"/>
                                            <ColumnDefinition Width="Auto"/>
                                        </Grid.ColumnDefinitions>
                                        <Grid Grid.Column="0">
                                            <TextBox x:Name="TxtTitleExe" FontFamily="Consolas" FontSize="12"
                                                     ToolTip="Path to your legally supplied Xbox Series executable (.exe)"/>
                                            <TextBlock x:Name="PhTitleExe" Text="Click Browse to select an Xbox Series executable (.exe)..."
                                                       IsHitTestVisible="False" VerticalAlignment="Center" Margin="12,0,10,0"
                                                       FontSize="12" Foreground="{DynamicResource TextMuted}"/>
                                        </Grid>
                                        <Button x:Name="BtnBrowseExe" Grid.Column="2" Content="Browse..." Style="{StaticResource SecondaryBtn}"/>
                                    </Grid>
                                </StackPanel>

                                <!-- Console Target Segmented Control + Quick Display Controls -->
                                <Grid Margin="0,20,0,0">
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="Auto"/>
                                        <ColumnDefinition Width="20"/>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="14"/>
                                        <ColumnDefinition Width="*"/>
                                    </Grid.ColumnDefinitions>

                                    <StackPanel Grid.Column="0">
                                        <TextBlock Text="Console target" Style="{StaticResource FieldLabel}"/>
                                        <Border Background="{DynamicResource BgSurface}" BorderBrush="{DynamicResource BorderSubtle}" BorderThickness="1" CornerRadius="6" Padding="3">
                                            <StackPanel Orientation="Horizontal">
                                                <Button x:Name="BtnSeriesX" Content="Series X" Style="{StaticResource SegBtn}" Tag="Active"/>
                                                <Button x:Name="BtnSeriesS" Content="Series S" Style="{StaticResource SegBtn}" Tag="Inactive"/>
                                            </StackPanel>
                                        </Border>
                                    </StackPanel>

                                    <StackPanel Grid.Column="2">
                                        <TextBlock Text="Frame rate cap" Style="{StaticResource FieldLabel}"/>
                                        <ComboBox x:Name="CmbQuickFrameRate">
                                            <ComboBoxItem Content="60 FPS" Tag="60"/>
                                            <ComboBoxItem Content="40 FPS" Tag="40"/>
                                            <ComboBoxItem Content="30 FPS" Tag="30"/>
                                            <ComboBoxItem Content="Uncapped" Tag="uncapped"/>
                                        </ComboBox>
                                    </StackPanel>

                                    <StackPanel Grid.Column="4">
                                        <TextBlock Text="Frame generation" Style="{StaticResource FieldLabel}"/>
                                        <ComboBox x:Name="CmbQuickFrameGen">
                                            <ComboBoxItem Content="In-Game F10" Tag="ini"/>
                                            <ComboBoxItem Content="Off" Tag="off"/>
                                            <ComboBoxItem Content="Intel XeSS 2x" Tag="xess2x"/>
                                            <ComboBoxItem Content="AMD FSR 2x" Tag="fsr2x"/>
                                            <ComboBoxItem Content="NVIDIA DLSS 2x" Tag="dlss2x"/>
                                            <ComboBoxItem Content="Built-in MVFG 2x" Tag="mvfg2x"/>
                                        </ComboBox>
                                    </StackPanel>
                                </Grid>

                                <!-- Computed Auto-Profile Summary Surface -->
                                <Border Background="{DynamicResource BgSurface}" BorderBrush="{DynamicResource BorderSubtle}" BorderThickness="1" CornerRadius="8" Padding="16,14" Margin="0,22,0,0">
                                    <StackPanel>
                                        <Grid Margin="0,0,0,10">
                                            <TextBlock Text="AUTO-TUNED RUNTIME PLAN" FontSize="11" FontWeight="SemiBold" Foreground="{DynamicResource TextMuted}"/>
                                            <TextBlock x:Name="TxtPlanBadge" Text="AMD-RDNA2 · 16 GB VRAM" FontSize="11" FontFamily="Consolas"
                                                       Foreground="{DynamicResource Accent}" HorizontalAlignment="Right"/>
                                        </Grid>
                                        <TextBlock x:Name="TxtPlanDescription" FontSize="12.5" Foreground="{DynamicResource TextSecondary}" TextWrapping="Wrap" Margin="0,0,0,12"/>
                                        <Border BorderBrush="{DynamicResource BorderSubtle}" BorderThickness="0,1,0,0" Padding="0,10,0,0">
                                            <Grid>
                                                <Grid.ColumnDefinitions>
                                                    <ColumnDefinition Width="*"/>
                                                    <ColumnDefinition Width="*"/>
                                                    <ColumnDefinition Width="*"/>
                                                    <ColumnDefinition Width="*"/>
                                                </Grid.ColumnDefinitions>
                                                <StackPanel Grid.Column="0">
                                                    <TextBlock Text="Stream budget" FontSize="11" Foreground="{DynamicResource TextMuted}"/>
                                                    <TextBlock x:Name="TxtSumBudget" Text="5000 MB" FontSize="12.5" FontFamily="Consolas" FontWeight="SemiBold" Margin="0,2,0,0"/>
                                                </StackPanel>
                                                <StackPanel Grid.Column="1">
                                                    <TextBlock Text="GPU upload pool" FontSize="11" Foreground="{DynamicResource TextMuted}"/>
                                                    <TextBlock x:Name="TxtSumPool" Text="TLSF 16 MiB" FontSize="12.5" FontFamily="Consolas" FontWeight="SemiBold" Margin="0,2,0,0"/>
                                                </StackPanel>
                                                <StackPanel Grid.Column="2">
                                                    <TextBlock Text="SRV DCC" FontSize="11" Foreground="{DynamicResource TextMuted}"/>
                                                    <TextBlock x:Name="TxtSumDcc" Text="Preserved" FontSize="12.5" FontFamily="Consolas" FontWeight="SemiBold" Margin="0,2,0,0"/>
                                                </StackPanel>
                                                <StackPanel Grid.Column="3">
                                                    <TextBlock Text="Frame pacing" FontSize="11" Foreground="{DynamicResource TextMuted}"/>
                                                    <TextBlock x:Name="TxtSumPacing" Text="Microsecond" FontSize="12.5" FontFamily="Consolas" FontWeight="SemiBold" Margin="0,2,0,0"/>
                                                </StackPanel>
                                            </Grid>
                                        </Border>
                                    </StackPanel>
                                </Border>

                                <!-- Compact Drop-In Module Readiness Strip -->
                                <Grid Margin="0,18,0,0">
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="Auto"/>
                                    </Grid.ColumnDefinitions>
                                    <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center">
                                        <TextBlock Text="DROP-IN MODULES" FontSize="10.5" FontWeight="SemiBold" Foreground="{DynamicResource TextMuted}" VerticalAlignment="Center" Margin="0,0,14,0"/>
                                        <Ellipse x:Name="MiniDotFsr" Width="7" Height="7" Fill="{DynamicResource StatusIdle}" VerticalAlignment="Center" Margin="0,0,6,0"/>
                                        <TextBlock Text="FSR" FontSize="12" Foreground="{DynamicResource TextSecondary}" VerticalAlignment="Center" Margin="0,0,14,0"/>
                                        <Ellipse x:Name="MiniDotXess" Width="7" Height="7" Fill="{DynamicResource StatusIdle}" VerticalAlignment="Center" Margin="0,0,6,0"/>
                                        <TextBlock Text="XeSS FG" FontSize="12" Foreground="{DynamicResource TextSecondary}" VerticalAlignment="Center" Margin="0,0,14,0"/>
                                        <Ellipse x:Name="MiniDotDlss" Width="7" Height="7" Fill="{DynamicResource StatusIdle}" VerticalAlignment="Center" Margin="0,0,6,0"/>
                                        <TextBlock Text="DLSS" FontSize="12" Foreground="{DynamicResource TextSecondary}" VerticalAlignment="Center" Margin="0,0,14,0"/>
                                        <Ellipse x:Name="MiniDotShaders" Width="7" Height="7" Fill="{DynamicResource StatusIdle}" VerticalAlignment="Center" Margin="0,0,6,0"/>
                                        <TextBlock Text="AMD Shaders" FontSize="12" Foreground="{DynamicResource TextSecondary}" VerticalAlignment="Center"/>
                                    </StackPanel>
                                    <Button x:Name="BtnManageMods" Grid.Column="1" Content="Manage modules" Style="{StaticResource SecondaryBtn}" Height="28" Padding="12,0" FontSize="12"/>
                                </Grid>
                            </StackPanel>

                            <!-- ==================== PAGE 2: GRAPHICS ==================== -->
                            <StackPanel x:Name="PageGraphics" Visibility="Collapsed">
                                <TextBlock Text="Graphics &amp; display" Style="{StaticResource PageTitle}"/>
                                <TextBlock Text="Configure output resolution, upscaling ratio, presentation mode, and F9 telemetry." Style="{StaticResource PageSub}"/>

                                <StackPanel Margin="0,18,0,0">
                                    <Border Style="{StaticResource SettingRow}">
                                        <Grid>
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="*"/>
                                                <ColumnDefinition Width="220"/>
                                            </Grid.ColumnDefinitions>
                                            <StackPanel VerticalAlignment="Center" Margin="0,0,16,0">
                                                <TextBlock Text="Output resolution" Style="{StaticResource RowTitle}"/>
                                                <TextBlock Text="Sets LARP_RESOLUTION or defers to in-game settings.ini." Style="{StaticResource RowDesc}"/>
                                            </StackPanel>
                                            <ComboBox x:Name="CmbResolution" Grid.Column="1" VerticalAlignment="Center">
                                                <ComboBoxItem Content="Native / Settings.ini" Tag="default"/>
                                                <ComboBoxItem Content="1920x1080 (1080p)" Tag="1920x1080"/>
                                                <ComboBoxItem Content="2560x1440 (1440p)" Tag="2560x1440"/>
                                                <ComboBoxItem Content="3840x2160 (4K)" Tag="3840x2160"/>
                                                <ComboBoxItem Content="1664x936 (936p)" Tag="1664x936"/>
                                                <ComboBoxItem Content="1280x720 (720p)" Tag="1280x720"/>
                                            </ComboBox>
                                        </Grid>
                                    </Border>

                                    <Border Style="{StaticResource SettingRow}">
                                        <Grid>
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="*"/>
                                                <ColumnDefinition Width="220"/>
                                            </Grid.ColumnDefinitions>
                                            <StackPanel VerticalAlignment="Center" Margin="0,0,16,0">
                                                <TextBlock Text="Upscaler scale" Style="{StaticResource RowTitle}"/>
                                                <TextBlock Text="Render ratio for FSR, DLSS, or XeSS. Leave on In-Game F10 to change live." Style="{StaticResource RowDesc}"/>
                                            </StackPanel>
                                            <ComboBox x:Name="CmbScale" Grid.Column="1" VerticalAlignment="Center">
                                                <ComboBoxItem Content="In-Game F10 (Default)" Tag="ini"/>
                                                <ComboBoxItem Content="Native AA (1.00)" Tag="1.0"/>
                                                <ComboBoxItem Content="Ultra Quality (0.77)" Tag="0.77"/>
                                                <ComboBoxItem Content="Quality (0.667)" Tag="0.667"/>
                                                <ComboBoxItem Content="Balanced (0.58)" Tag="0.58"/>
                                                <ComboBoxItem Content="Performance (0.50)" Tag="0.50"/>
                                            </ComboBox>
                                        </Grid>
                                    </Border>

                                    <Border Style="{StaticResource SettingRow}">
                                        <Grid>
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="*"/>
                                                <ColumnDefinition Width="220"/>
                                            </Grid.ColumnDefinitions>
                                            <StackPanel VerticalAlignment="Center" Margin="0,0,16,0">
                                                <TextBlock Text="Display mode" Style="{StaticResource RowTitle}"/>
                                                <TextBlock Text="Borderless uses exact-size DXGI flip presentation. Alt+Enter toggles live." Style="{StaticResource RowDesc}"/>
                                            </StackPanel>
                                            <ComboBox x:Name="CmbDisplayMode" Grid.Column="1" VerticalAlignment="Center">
                                                <ComboBoxItem Content="Borderless Fullscreen" Tag="borderless"/>
                                                <ComboBoxItem Content="Windowed" Tag="windowed"/>
                                            </ComboBox>
                                        </Grid>
                                    </Border>

                                    <Border Style="{StaticResource SettingRow}">
                                        <Grid>
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="*"/>
                                                <ColumnDefinition Width="220"/>
                                            </Grid.ColumnDefinitions>
                                            <StackPanel VerticalAlignment="Center" Margin="0,0,16,0">
                                                <TextBlock Text="F9 performance overlay" Style="{StaticResource RowTitle}"/>
                                                <TextBlock Text="Initial overlay state at launch. Press F9 in-game anytime to cycle." Style="{StaticResource RowDesc}"/>
                                            </StackPanel>
                                            <ComboBox x:Name="CmbOverlay" Grid.Column="1" VerticalAlignment="Center">
                                                <ComboBoxItem Content="Mini bar" Tag="mini"/>
                                                <ComboBoxItem Content="Full telemetry" Tag="medium"/>
                                                <ComboBoxItem Content="Off" Tag="off"/>
                                            </ComboBox>
                                        </Grid>
                                    </Border>

                                    <Border BorderThickness="0" Padding="0,12">
                                        <Grid>
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="*"/>
                                                <ColumnDefinition Width="Auto"/>
                                            </Grid.ColumnDefinitions>
                                            <StackPanel VerticalAlignment="Center" Margin="0,0,16,0">
                                                <TextBlock Text="VRR / FreeSync downscale override (ALLOW_TEARING)" Style="{StaticResource RowTitle}"/>
                                                <TextBlock Text="Keep off on DSC monitors when output exceeds native display resolution. Enable to engage FreeSync LFC while downscaling." Style="{StaticResource RowDesc}"/>
                                            </StackPanel>
                                            <CheckBox x:Name="ChkAllowTearing" Grid.Column="1" Style="{StaticResource PillToggle}" VerticalAlignment="Center"/>
                                        </Grid>
                                    </Border>
                                </StackPanel>
                            </StackPanel>

                            <!-- ==================== PAGE 3: ENGINE ==================== -->
                            <StackPanel x:Name="PageEngine" Visibility="Collapsed">
                                <TextBlock Text="Engine &amp; hardware tuning" Style="{StaticResource PageTitle}"/>
                                <TextBlock Text="Override GPU architecture profiles, memory pools, and low-level D3D12 optimizations." Style="{StaticResource PageSub}"/>

                                <Grid Margin="0,18,0,6">
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="14"/>
                                        <ColumnDefinition Width="*"/>
                                    </Grid.ColumnDefinitions>
                                    <StackPanel Grid.Column="0">
                                        <TextBlock Text="Hardware profile" Style="{StaticResource FieldLabel}"/>
                                        <ComboBox x:Name="CmbProfile">
                                            <ComboBoxItem Content="Auto-Detect (Recommended)" Tag="Auto"/>
                                            <ComboBoxItem Content="AMD RDNA 2 (RX 6000)" Tag="AMD-RDNA2"/>
                                            <ComboBoxItem Content="AMD RDNA 3/4 (RX 7000/9000)" Tag="AMD-RDNA34"/>
                                            <ComboBoxItem Content="NVIDIA GeForce RTX" Tag="NVIDIA-RTX"/>
                                            <ComboBoxItem Content="Intel Arc" Tag="Intel-Arc"/>
                                            <ComboBoxItem Content="Safe 8 GB VRAM Mode" Tag="Safe-8GB"/>
                                        </ComboBox>
                                    </StackPanel>
                                    <StackPanel Grid.Column="2">
                                        <TextBlock Text="Streaming memory budget" Style="{StaticResource FieldLabel}"/>
                                        <ComboBox x:Name="CmbStreamBudget">
                                            <ComboBoxItem Content="Auto (VRAM &amp; RAM scaled)" Tag="auto"/>
                                            <ComboBoxItem Content="3000 MB (8 GB VRAM)" Tag="3000"/>
                                            <ComboBoxItem Content="4000 MB (10-12 GB VRAM)" Tag="4000"/>
                                            <ComboBoxItem Content="5000 MB (16 GB VRAM/RAM)" Tag="5000"/>
                                            <ComboBoxItem Content="Default (24+ GB RAM)" Tag="default"/>
                                        </ComboBox>
                                    </StackPanel>
                                </Grid>

                                <Border Style="{StaticResource SettingRow}">
                                    <Grid>
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="*"/>
                                            <ColumnDefinition Width="Auto"/>
                                        </Grid.ColumnDefinitions>
                                        <StackPanel VerticalAlignment="Center" Margin="0,0,16,0">
                                            <TextBlock Text="D3D12MA GPU_UPLOAD buffer pool" Style="{StaticResource RowTitle}"/>
                                            <TextBlock Text="Pools sub-4 MiB ReBAR uploads in a 16 MiB TLSF heap to prevent CreateCommittedResource stalls." Style="{StaticResource RowDesc}"/>
                                        </StackPanel>
                                        <CheckBox x:Name="ChkGpuUploadPool" Grid.Column="1" Style="{StaticResource PillToggle}" VerticalAlignment="Center"/>
                                    </Grid>
                                </Border>

                                <Border Style="{StaticResource SettingRow}">
                                    <Grid>
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="*"/>
                                            <ColumnDefinition Width="Auto"/>
                                        </Grid.ColumnDefinitions>
                                        <StackPanel VerticalAlignment="Center" Margin="0,0,16,0">
                                            <TextBlock Text="Preserve SRV DCC / HTILE compression" Style="{StaticResource RowTitle}"/>
                                            <TextBlock Text="Keeps compressed SHADER_RESOURCE layouts across barriers with plane-0 depth-stencil safety." Style="{StaticResource RowDesc}"/>
                                        </StackPanel>
                                        <CheckBox x:Name="ChkPreserveDcc" Grid.Column="1" Style="{StaticResource PillToggle}" VerticalAlignment="Center"/>
                                    </Grid>
                                </Border>

                                <Border Style="{StaticResource SettingRow}">
                                    <Grid>
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="*"/>
                                            <ColumnDefinition Width="Auto"/>
                                        </Grid.ColumnDefinitions>
                                        <StackPanel VerticalAlignment="Center" Margin="0,0,16,0">
                                            <TextBlock Text="Microsecond even frame pacing" Style="{StaticResource RowTitle}"/>
                                            <TextBlock Text="High-resolution waitable timer + spin tail for 30/40/60 FPS caps (auto-bypassed during XeSS FG)." Style="{StaticResource RowDesc}"/>
                                        </StackPanel>
                                        <CheckBox x:Name="ChkEvenPacing" Grid.Column="1" Style="{StaticResource PillToggle}" VerticalAlignment="Center"/>
                                    </Grid>
                                </Border>

                                <Border Style="{StaticResource SettingRow}">
                                    <Grid>
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="*"/>
                                            <ColumnDefinition Width="Auto"/>
                                        </Grid.ColumnDefinitions>
                                        <StackPanel VerticalAlignment="Center" Margin="0,0,16,0">
                                            <TextBlock Text="Force stereo audio mix" Style="{StaticResource RowTitle}"/>
                                            <TextBlock Text="Forces 2-channel stereo output for headphones or capture setups." Style="{StaticResource RowDesc}"/>
                                        </StackPanel>
                                        <CheckBox x:Name="ChkForceStereo" Grid.Column="1" Style="{StaticResource PillToggle}" VerticalAlignment="Center"/>
                                    </Grid>
                                </Border>

                                <StackPanel Margin="0,12,0,0">
                                    <TextBlock Text="Optional title CLI arguments (passed after --)" Style="{StaticResource FieldLabel}"/>
                                    <Grid>
                                        <TextBox x:Name="TxtExtraArgs" FontFamily="Consolas" FontSize="12"/>
                                        <TextBlock x:Name="PhExtraArgs" Text="Optional arguments passed to the title after -- (leave blank by default)"
                                                   IsHitTestVisible="False" VerticalAlignment="Center" Margin="12,0,10,0"
                                                   FontSize="12" Foreground="{DynamicResource TextMuted}"/>
                                    </Grid>
                                </StackPanel>
                            </StackPanel>

                            <!-- ==================== PAGE 4: MODULES ==================== -->
                            <StackPanel x:Name="PageModules" Visibility="Collapsed">
                                <TextBlock Text="Optional drop-in modules" Style="{StaticResource PageTitle}"/>
                                <TextBlock Text="VORTEX bundles zero proprietary DLLs. Drop official vendor redistributables into bin\ to activate them." Style="{StaticResource PageSub}"/>

                                <StackPanel Margin="0,18,0,0">
                                    <Border Style="{StaticResource SettingRow}">
                                        <Grid>
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="18"/>
                                                <ColumnDefinition Width="*"/>
                                                <ColumnDefinition Width="Auto"/>
                                            </Grid.ColumnDefinitions>
                                            <Ellipse x:Name="DotFsr" Width="8" Height="8" Fill="{DynamicResource StatusIdle}" VerticalAlignment="Center" HorizontalAlignment="Left"/>
                                            <StackPanel Grid.Column="1" VerticalAlignment="Center">
                                                <TextBlock Text="AMD FidelityFX Super Resolution (FSR)" Style="{StaticResource RowTitle}"/>
                                                <TextBlock x:Name="TxtModFsr" Text="bin\fsr  |  Not installed (optional)" Style="{StaticResource RowDesc}" FontFamily="Consolas"/>
                                            </StackPanel>
                                            <Button x:Name="BtnOpenFsr" Grid.Column="2" Content="Open folder" Style="{StaticResource SecondaryBtn}" Height="30" Padding="12,0"/>
                                        </Grid>
                                    </Border>

                                    <Border Style="{StaticResource SettingRow}">
                                        <Grid>
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="18"/>
                                                <ColumnDefinition Width="*"/>
                                                <ColumnDefinition Width="Auto"/>
                                            </Grid.ColumnDefinitions>
                                            <Ellipse x:Name="DotXess" Width="8" Height="8" Fill="{DynamicResource StatusIdle}" VerticalAlignment="Center" HorizontalAlignment="Left"/>
                                            <StackPanel Grid.Column="1" VerticalAlignment="Center">
                                                <TextBlock Text="Intel XeSS &amp; Frame Generation (Universal SM 6.4+)" Style="{StaticResource RowTitle}"/>
                                                <TextBlock x:Name="TxtModXess" Text="bin\xess  |  Not installed (optional)" Style="{StaticResource RowDesc}" FontFamily="Consolas"/>
                                            </StackPanel>
                                            <Button x:Name="BtnOpenXess" Grid.Column="2" Content="Open folder" Style="{StaticResource SecondaryBtn}" Height="30" Padding="12,0"/>
                                        </Grid>
                                    </Border>

                                    <Border Style="{StaticResource SettingRow}">
                                        <Grid>
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="18"/>
                                                <ColumnDefinition Width="*"/>
                                                <ColumnDefinition Width="Auto"/>
                                            </Grid.ColumnDefinitions>
                                            <Ellipse x:Name="DotDlss" Width="8" Height="8" Fill="{DynamicResource StatusIdle}" VerticalAlignment="Center" HorizontalAlignment="Left"/>
                                            <StackPanel Grid.Column="1" VerticalAlignment="Center">
                                                <TextBlock Text="NVIDIA DLSS / Streamline" Style="{StaticResource RowTitle}"/>
                                                <TextBlock x:Name="TxtModDlss" Text="bin\dlss  |  Not installed (optional)" Style="{StaticResource RowDesc}" FontFamily="Consolas"/>
                                            </StackPanel>
                                            <Button x:Name="BtnOpenDlss" Grid.Column="2" Content="Open folder" Style="{StaticResource SecondaryBtn}" Height="30" Padding="12,0"/>
                                        </Grid>
                                    </Border>

                                    <Border Style="{StaticResource SettingRow}">
                                        <Grid>
                                            <Grid.ColumnDefinitions>
                                                <ColumnDefinition Width="18"/>
                                                <ColumnDefinition Width="*"/>
                                                <ColumnDefinition Width="Auto"/>
                                            </Grid.ColumnDefinitions>
                                            <Ellipse x:Name="DotShaders" Width="8" Height="8" Fill="{DynamicResource StatusIdle}" VerticalAlignment="Center" HorizontalAlignment="Left"/>
                                            <StackPanel Grid.Column="1" VerticalAlignment="Center">
                                                <TextBlock Text="AMD Replacement Shaders (RDNA 2/3/4 only)" Style="{StaticResource RowTitle}"/>
                                                <TextBlock x:Name="TxtModShaders" Text="bin\shader-replace\heap-2097152  |  Not installed (optional)" Style="{StaticResource RowDesc}" FontFamily="Consolas"/>
                                            </StackPanel>
                                            <Button x:Name="BtnOpenShaders" Grid.Column="2" Content="Open folder" Style="{StaticResource SecondaryBtn}" Height="30" Padding="12,0"/>
                                        </Grid>
                                    </Border>

                                    <StackPanel Orientation="Horizontal" Margin="0,16,0,0">
                                        <Button x:Name="BtnRefreshMods" Content="Rescan modules" Style="{StaticResource SecondaryBtn}" Margin="0,0,8,0"/>
                                        <Button x:Name="BtnOpenLogs"    Content="Open logs"      Style="{StaticResource SecondaryBtn}" Margin="0,0,8,0"/>
                                        <Button x:Name="BtnOpenData"    Content="Open data"      Style="{StaticResource SecondaryBtn}"/>
                                    </StackPanel>
                                </StackPanel>
                            </StackPanel>
                        </Grid>
                    </ScrollViewer>

                    <!-- Docked Bottom Action Bar -->
                    <Border Grid.Row="1" Background="{DynamicResource BgSidebar}" BorderBrush="{DynamicResource BorderSubtle}" BorderThickness="0,1,0,0" Padding="24,13">
                        <Grid>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="10"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <TextBlock x:Name="TxtStatus" Grid.Column="0" VerticalAlignment="Center" FontSize="12"
                                       Foreground="{DynamicResource TextMuted}" TextTrimming="CharacterEllipsis"
                                       Text="F10 Settings  |  F9 Telemetry  |  Alt+Enter Borderless"/>
                            <Button x:Name="BtnPreview" Grid.Column="1" Content="Dry-Run Plan" Style="{StaticResource SecondaryBtn}" Height="38"/>
                            <Button x:Name="BtnLaunch"  Grid.Column="3" Content="Launch VORTEX" Style="{StaticResource PrimaryBtn}"/>
                        </Grid>
                    </Border>
                </Grid>
            </Grid>
        </Grid>
    </Border>
</Window>
'@

$reader = [System.Xml.XmlReader]::Create((New-Object System.IO.StringReader($xaml)))
$win = [System.Windows.Markup.XamlReader]::Load($reader)

# Bind controls
$BtnMin              = $win.FindName('BtnMin')
$BtnClose            = $win.FindName('BtnClose')

$NavLaunch           = $win.FindName('NavLaunch')
$NavGraphics         = $win.FindName('NavGraphics')
$NavEngine           = $win.FindName('NavEngine')
$NavModules          = $win.FindName('NavModules')
$PageLaunch          = $win.FindName('PageLaunch')
$PageGraphics        = $win.FindName('PageGraphics')
$PageEngine          = $win.FindName('PageEngine')
$PageModules         = $win.FindName('PageModules')

$TxtSideProfile      = $win.FindName('TxtSideProfile')
$TxtSideGpu          = $win.FindName('TxtSideGpu')
$TxtSideSpecs        = $win.FindName('TxtSideSpecs')
$TxtSideCpuDisplay   = $win.FindName('TxtSideCpuDisplay')

$TxtLaunchSub        = $win.FindName('TxtLaunchSub')
$TxtTitleExe         = $win.FindName('TxtTitleExe')
$PhTitleExe          = $win.FindName('PhTitleExe')
$BtnBrowseExe        = $win.FindName('BtnBrowseExe')
$BtnSeriesX          = $win.FindName('BtnSeriesX')
$BtnSeriesS          = $win.FindName('BtnSeriesS')
$CmbQuickFrameRate   = $win.FindName('CmbQuickFrameRate')
$CmbQuickFrameGen    = $win.FindName('CmbQuickFrameGen')
$TxtPlanBadge        = $win.FindName('TxtPlanBadge')
$TxtPlanDescription  = $win.FindName('TxtPlanDescription')
$TxtSumBudget        = $win.FindName('TxtSumBudget')
$TxtSumPool          = $win.FindName('TxtSumPool')
$TxtSumDcc           = $win.FindName('TxtSumDcc')
$TxtSumPacing        = $win.FindName('TxtSumPacing')
$MiniDotFsr          = $win.FindName('MiniDotFsr')
$MiniDotXess         = $win.FindName('MiniDotXess')
$MiniDotDlss         = $win.FindName('MiniDotDlss')
$MiniDotShaders      = $win.FindName('MiniDotShaders')
$BtnManageMods       = $win.FindName('BtnManageMods')

$CmbResolution       = $win.FindName('CmbResolution')
$CmbScale            = $win.FindName('CmbScale')
$CmbDisplayMode      = $win.FindName('CmbDisplayMode')
$CmbOverlay          = $win.FindName('CmbOverlay')
$ChkAllowTearing     = $win.FindName('ChkAllowTearing')

$CmbProfile          = $win.FindName('CmbProfile')
$CmbStreamBudget     = $win.FindName('CmbStreamBudget')
$ChkGpuUploadPool    = $win.FindName('ChkGpuUploadPool')
$ChkPreserveDcc      = $win.FindName('ChkPreserveDcc')
$ChkEvenPacing       = $win.FindName('ChkEvenPacing')
$ChkForceStereo      = $win.FindName('ChkForceStereo')
$TxtExtraArgs        = $win.FindName('TxtExtraArgs')
$PhExtraArgs         = $win.FindName('PhExtraArgs')

$DotFsr              = $win.FindName('DotFsr')
$DotXess             = $win.FindName('DotXess')
$DotDlss             = $win.FindName('DotDlss')
$DotShaders          = $win.FindName('DotShaders')
$TxtModFsr           = $win.FindName('TxtModFsr')
$TxtModXess          = $win.FindName('TxtModXess')
$TxtModDlss          = $win.FindName('TxtModDlss')
$TxtModShaders       = $win.FindName('TxtModShaders')
$BtnOpenFsr          = $win.FindName('BtnOpenFsr')
$BtnOpenXess         = $win.FindName('BtnOpenXess')
$BtnOpenDlss         = $win.FindName('BtnOpenDlss')
$BtnOpenShaders      = $win.FindName('BtnOpenShaders')
$BtnRefreshMods      = $win.FindName('BtnRefreshMods')
$BtnOpenLogs         = $win.FindName('BtnOpenLogs')
$BtnOpenData         = $win.FindName('BtnOpenData')

$TxtStatus           = $win.FindName('TxtStatus')
$BtnPreview          = $win.FindName('BtnPreview')
$BtnLaunch           = $win.FindName('BtnLaunch')

$script:ActiveConsole = if ($cfg.Console -eq 'series-s') { 'series-s' } else { 'series-x' }

function Select-ComboByTag {
    param($Combo, [string]$TagValue)
    foreach ($item in $Combo.Items) {
        if ([string]$item.Tag -ieq $TagValue) {
            $Combo.SelectedItem = $item
            return
        }
    }
    if ($Combo.Items.Count -gt 0) { $Combo.SelectedIndex = 0 }
}

function Get-ComboTag {
    param($Combo, [string]$Fallback)
    if ($null -ne $Combo.SelectedItem -and $null -ne $Combo.SelectedItem.Tag) {
        return [string]$Combo.SelectedItem.Tag
    }
    return $Fallback
}

function Set-ActivePage {
    param([string]$PageName)
    $pages = @{
        Launch   = @{ Btn = $NavLaunch;   Panel = $PageLaunch }
        Graphics = @{ Btn = $NavGraphics; Panel = $PageGraphics }
        Engine   = @{ Btn = $NavEngine;   Panel = $PageEngine }
        Modules  = @{ Btn = $NavModules;  Panel = $PageModules }
    }
    foreach ($k in $pages.Keys) {
        if ($k -eq $PageName) {
            $pages[$k].Btn.Tag = 'Active'
            $pages[$k].Panel.Visibility = 'Visible'
        } else {
            $pages[$k].Btn.Tag = 'Inactive'
            $pages[$k].Panel.Visibility = 'Collapsed'
        }
    }
}

function Set-ConsoleTarget {
    param([string]$Target)
    $script:ActiveConsole = if ($Target -eq 'series-s') { 'series-s' } else { 'series-x' }
    if ($script:ActiveConsole -eq 'series-x') {
        $BtnSeriesX.Tag = 'Active'
        $BtnSeriesS.Tag = 'Inactive'
    } else {
        $BtnSeriesX.Tag = 'Inactive'
        $BtnSeriesS.Tag = 'Active'
    }
}

function Update-Summary {
    $selProfile = Get-ComboTag $CmbProfile 'Auto'
    $effProfile = if ($selProfile -eq 'Auto') { $hw.DetectedProfile } else { $selProfile }
    $effVram = if ($effProfile -eq 'Safe-8GB') { [Math]::Min($hw.VramGb, 8) } else { $hw.VramGb }

    $TxtSideProfile.Text = $effProfile
    $TxtPlanBadge.Text = "{0}  |  {1} GB VRAM" -f $effProfile, $hw.VramGb

    switch ($effProfile) {
        'AMD-RDNA2' {
            $TxtPlanDescription.Text = "SM 6.2 FP16/FMA, host-float med3, RT whole-heap, and VRAM-scaled mip caching enabled for RDNA 2. Optional FSR, XeSS FG, and AMD replacement shaders auto-load when present."
        }
        'AMD-RDNA34' {
            $TxtPlanDescription.Text = "FP16/FMA, RT whole-heap, and high-bandwidth VRAM mip retention enabled for RDNA 3/4. Optional FSR and XeSS FG auto-load when present."
        }
        'NVIDIA-RTX' {
            $TxtPlanDescription.Text = "Clean NVIDIA RTX pipeline with zero AMD shader overrides. Native Streamline DLSS/Reflex ready, paired with TLSF upload pooling and SRV DCC preservation."
        }
        'Intel-Arc' {
            $TxtPlanDescription.Text = "Clean Intel Arc configuration with zero AMD overrides, XeSS auto-detection, TLSF upload pooling, and VRAM-scaled streaming budgets."
        }
        default {
            $TxtPlanDescription.Text = "Safe 8 GB VRAM profile: ALIAS_SHARE=1, 3000 MB streaming cap, 256 MiB mip cache, and 128 MiB RT positions to prevent shared system-RAM spill."
        }
    }

    $rawBudget = Get-ComboTag $CmbStreamBudget 'auto'
    if ($rawBudget -eq 'auto') {
        if ($effVram -le 8) { $resolvedBudget = '3000 MB' }
        elseif ($effVram -le 12) { $resolvedBudget = '4000 MB' }
        elseif ($hw.RamGb -le 20) { $resolvedBudget = '5000 MB' }
        else { $resolvedBudget = 'Default' }
    } elseif ($rawBudget -eq 'default') {
        $resolvedBudget = 'Default'
    } else {
        $resolvedBudget = "$rawBudget MB"
    }

    $TxtSumBudget.Text = $resolvedBudget
    $TxtSumPool.Text   = if ($ChkGpuUploadPool.IsChecked) { 'TLSF 16 MiB' } else { 'Committed' }
    $TxtSumDcc.Text    = if ($ChkPreserveDcc.IsChecked)   { 'Preserved' } else { 'Generic' }
    $TxtSumPacing.Text = if ($ChkEvenPacing.IsChecked)    { 'Microsecond' } else { 'Standard' }
}

function Refresh-Modules {
    $okBrush   = ConvertTo-Brush $CrimsonTheme.StatusOk
    $idleBrush = ConvertTo-Brush $CrimsonTheme.StatusIdle

    $fsrDlls  = @(Get-ChildItem -LiteralPath (Join-Path $binDir 'fsr')  -Filter '*.dll' -ErrorAction SilentlyContinue)
    $xessDlls = @(Get-ChildItem -LiteralPath (Join-Path $binDir 'xess') -Filter '*.dll' -ErrorAction SilentlyContinue)
    $dlssDlls = @(Get-ChildItem -LiteralPath (Join-Path $binDir 'dlss') -Filter '*.dll' -ErrorAction SilentlyContinue)
    $shdFiles = @(Get-ChildItem -LiteralPath (Join-Path (Join-Path $binDir 'shader-replace') 'heap-2097152') -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -match '^\.(dxil|cso|bin)$' })

    $DotFsr.Fill      = if ($fsrDlls.Count -gt 0)  { $okBrush } else { $idleBrush }
    $DotXess.Fill     = if ($xessDlls.Count -gt 0) { $okBrush } else { $idleBrush }
    $DotDlss.Fill     = if ($dlssDlls.Count -gt 0) { $okBrush } else { $idleBrush }
    $DotShaders.Fill  = if ($shdFiles.Count -gt 0) { $okBrush } else { $idleBrush }
    $MiniDotFsr.Fill     = $DotFsr.Fill
    $MiniDotXess.Fill    = $DotXess.Fill
    $MiniDotDlss.Fill    = $DotDlss.Fill
    $MiniDotShaders.Fill = $DotShaders.Fill

    $TxtModFsr.Text     = if ($fsrDlls.Count -gt 0)  { "bin\fsr  |  Ready ($($fsrDlls.Count) DLLs detected)" }  else { "bin\fsr  |  Optional drop-in (empty)" }
    $TxtModXess.Text    = if ($xessDlls.Count -gt 0) { "bin\xess  |  Ready ($($xessDlls.Count) DLLs detected)" } else { "bin\xess  |  Optional drop-in (empty)" }
    $TxtModDlss.Text    = if ($dlssDlls.Count -gt 0) { "bin\dlss  |  Ready ($($dlssDlls.Count) DLLs detected)" } else { "bin\dlss  |  Optional drop-in (empty)" }
    $TxtModShaders.Text = if ($shdFiles.Count -gt 0) { "bin\shader-replace\heap-2097152  |  Ready ($($shdFiles.Count) shaders)" } else { "bin\shader-replace\heap-2097152  |  Optional (empty)" }
}

function Show-DarkDialog {
    param([string]$Heading, [string]$BodyText, [switch]$Monospace)
    $t = $CrimsonTheme
    $dlg = New-Object System.Windows.Window
    $dlg.Title = $Heading
    $dlg.Width = 620
    $dlg.Height = 460
    $dlg.WindowStartupLocation = 'CenterOwner'
    $dlg.Owner = $win
    $dlg.Background = ConvertTo-Brush $t.BgBase
    $dlg.Foreground = ConvertTo-Brush $t.TextPrimary
    $dlg.ResizeMode = 'CanResizeWithGrip'

    $grid = New-Object System.Windows.Controls.Grid
    $grid.Margin = New-Object System.Windows.Thickness(20)
    $r1 = New-Object System.Windows.Controls.RowDefinition; $r1.Height = [System.Windows.GridLength]::Auto
    $r2 = New-Object System.Windows.Controls.RowDefinition; $r2.Height = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
    $r3 = New-Object System.Windows.Controls.RowDefinition; $r3.Height = [System.Windows.GridLength]::Auto
    $grid.RowDefinitions.Add($r1); $grid.RowDefinitions.Add($r2); $grid.RowDefinitions.Add($r3)

    $hdr = New-Object System.Windows.Controls.TextBlock
    $hdr.Text = $Heading
    $hdr.FontSize = 16
    $hdr.FontWeight = 'SemiBold'
    $hdr.Foreground = ConvertTo-Brush $t.TextPrimary
    $hdr.Margin = New-Object System.Windows.Thickness(0,0,0,12)
    [System.Windows.Controls.Grid]::SetRow($hdr, 0)

    $tb = New-Object System.Windows.Controls.TextBox
    $tb.Text = $BodyText
    $tb.IsReadOnly = $true
    $tb.TextWrapping = 'NoWrap'
    $tb.HorizontalScrollBarVisibility = 'Auto'
    $tb.VerticalScrollBarVisibility = 'Auto'
    $tb.Background = ConvertTo-Brush $t.BgSurface
    $tb.Foreground = ConvertTo-Brush $t.TextPrimary
    $tb.BorderBrush = ConvertTo-Brush $t.BorderSubtle
    $tb.Padding = New-Object System.Windows.Thickness(12)
    if ($Monospace) { $tb.FontFamily = New-Object System.Windows.Media.FontFamily('Consolas'); $tb.FontSize = 12 }
    [System.Windows.Controls.Grid]::SetRow($tb, 1)

    $btn = New-Object System.Windows.Controls.Button
    $btn.Content = 'Close'
    $btn.Width = 96
    $btn.Height = 34
    $btn.Margin = New-Object System.Windows.Thickness(0,14,0,0)
    $btn.HorizontalAlignment = 'Right'
    $btn.Background = ConvertTo-Brush $t.Accent
    $btn.Foreground = ConvertTo-Brush $t.CtaText
    $btn.FontWeight = 'SemiBold'
    $btn.BorderThickness = New-Object System.Windows.Thickness(0)
    $btn.Add_Click({ $dlg.Close() })
    [System.Windows.Controls.Grid]::SetRow($btn, 2)

    $grid.Children.Add($hdr) | Out-Null
    $grid.Children.Add($tb)  | Out-Null
    $grid.Children.Add($btn) | Out-Null
    $dlg.Content = $grid
    $null = $dlg.ShowDialog()
}

function Build-RunnerParams {
    param([switch]$DryRunMode)
    $p = @{
        TitleExe      = $TxtTitleExe.Text.Trim()
        Profile       = Get-ComboTag $CmbProfile 'Auto'
        Theme         = 'crimson'
        Console       = $script:ActiveConsole
        Resolution    = Get-ComboTag $CmbResolution 'default'
        UpscalerScale = Get-ComboTag $CmbScale 'ini'
        FrameRate     = Get-ComboTag $CmbQuickFrameRate '60'
        FrameGen      = Get-ComboTag $CmbQuickFrameGen 'ini'
        DisplayMode   = Get-ComboTag $CmbDisplayMode 'borderless'
        Overlay       = Get-ComboTag $CmbOverlay 'mini'
        StreamBudget  = Get-ComboTag $CmbStreamBudget 'auto'
        ExtraArgs     = $TxtExtraArgs.Text.Trim()
    }
    if (-not $ChkEvenPacing.IsChecked)    { $p['NoEvenPacing']    = $true }
    if (-not $ChkGpuUploadPool.IsChecked) { $p['NoGpuUploadPool'] = $true }
    if (-not $ChkPreserveDcc.IsChecked)   { $p['NoPreserveDcc']   = $true }
    if ($ChkAllowTearing.IsChecked)       { $p['AllowTearing']    = $true }
    if ($ChkForceStereo.IsChecked)        { $p['ForceStereo']     = $true }
    if ($DryRunMode)                      { $p['DryRun']          = $true }
    return $p
}

function Collect-UiConfig {
    return [ordered]@{
        TitleExe      = $TxtTitleExe.Text.Trim()
        Theme         = 'crimson'
        Profile       = Get-ComboTag $CmbProfile 'Auto'
        Console       = $script:ActiveConsole
        Resolution    = Get-ComboTag $CmbResolution 'default'
        UpscalerScale = Get-ComboTag $CmbScale 'ini'
        FrameRate     = Get-ComboTag $CmbQuickFrameRate '60'
        FrameGen      = Get-ComboTag $CmbQuickFrameGen 'ini'
        DisplayMode   = Get-ComboTag $CmbDisplayMode 'borderless'
        Overlay       = Get-ComboTag $CmbOverlay 'mini'
        StreamBudget  = Get-ComboTag $CmbStreamBudget 'auto'
        EvenPacing    = [bool]$ChkEvenPacing.IsChecked
        GpuUploadPool = [bool]$ChkGpuUploadPool.IsChecked
        PreserveDcc   = [bool]$ChkPreserveDcc.IsChecked
        AllowTearing  = [bool]$ChkAllowTearing.IsChecked
        ForceStereo   = [bool]$ChkForceStereo.IsChecked
        ExtraArgs     = $TxtExtraArgs.Text.Trim()
    }
}

function Open-FolderSafe {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Force -Path $Path | Out-Null
    }
    Start-Process explorer.exe -ArgumentList $Path
}

# Populate hardware & persisted state
$TxtSideGpu.Text        = $hw.GpuName
$TxtSideSpecs.Text      = "{0} GB VRAM  |  {1} GB RAM" -f $hw.VramGb, $hw.RamGb
$TxtSideCpuDisplay.Text = "{0}C/{1}T  |  {2}x{3} {4}Hz" -f $hw.Cores, $hw.Threads, $hw.MonitorWidth, $hw.MonitorHeight, $hw.MonitorHz

function Update-Placeholders {
    $PhTitleExe.Visibility  = if ([string]::IsNullOrWhiteSpace($TxtTitleExe.Text))  { 'Visible' } else { 'Collapsed' }
    $PhExtraArgs.Visibility = if ([string]::IsNullOrWhiteSpace($TxtExtraArgs.Text)) { 'Visible' } else { 'Collapsed' }
}

$TxtTitleExe.Text  = [string]$cfg.TitleExe
$TxtExtraArgs.Text = [string]$cfg.ExtraArgs
Update-Placeholders
Set-ConsoleTarget ([string]$cfg.Console)
Select-ComboByTag $CmbQuickFrameRate ([string]$cfg.FrameRate)
Select-ComboByTag $CmbQuickFrameGen  ([string]$cfg.FrameGen)
Select-ComboByTag $CmbResolution     ([string]$cfg.Resolution)
Select-ComboByTag $CmbScale          ([string]$cfg.UpscalerScale)
Select-ComboByTag $CmbDisplayMode    ([string]$cfg.DisplayMode)
Select-ComboByTag $CmbOverlay        ([string]$cfg.Overlay)
Select-ComboByTag $CmbProfile        ([string]$cfg.Profile)
Select-ComboByTag $CmbStreamBudget   ([string]$cfg.StreamBudget)
$ChkEvenPacing.IsChecked    = [bool]$cfg.EvenPacing
$ChkGpuUploadPool.IsChecked = [bool]$cfg.GpuUploadPool
$ChkPreserveDcc.IsChecked   = [bool]$cfg.PreserveDcc
$ChkAllowTearing.IsChecked  = [bool]$cfg.AllowTearing
$ChkForceStereo.IsChecked   = [bool]$cfg.ForceStereo

Refresh-Modules
Update-Summary
Set-ActivePage 'Launch'

# Event wiring
$BtnMin.Add_Click({ $win.WindowState = 'Minimized' })
$BtnClose.Add_Click({ $win.Close() })

$NavLaunch.Add_Click({   Set-ActivePage 'Launch' })
$NavGraphics.Add_Click({ Set-ActivePage 'Graphics' })
$NavEngine.Add_Click({   Set-ActivePage 'Engine' })
$NavModules.Add_Click({  Refresh-Modules; Set-ActivePage 'Modules' })
$BtnManageMods.Add_Click({ Refresh-Modules; Set-ActivePage 'Modules' })
$TxtTitleExe.Add_TextChanged({ Update-Placeholders })
$TxtExtraArgs.Add_TextChanged({ Update-Placeholders })

$BtnSeriesX.Add_Click({ Set-ConsoleTarget 'series-x' })
$BtnSeriesS.Add_Click({ Set-ConsoleTarget 'series-s' })

$CmbProfile.Add_SelectionChanged({ Update-Summary })
$CmbStreamBudget.Add_SelectionChanged({ Update-Summary })
$ChkGpuUploadPool.Add_Click({ Update-Summary })
$ChkPreserveDcc.Add_Click({ Update-Summary })
$ChkEvenPacing.Add_Click({ Update-Summary })

$BtnBrowseExe.Add_Click({
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Title = 'Select Xbox Series Title Executable (.exe)'
    $dlg.Filter = 'Xbox Series Executable (*.exe)|*.exe|All Files (*.*)|*.*'
    if ($TxtTitleExe.Text -and (Test-Path -LiteralPath (Split-Path -Parent $TxtTitleExe.Text))) {
        $dlg.InitialDirectory = Split-Path -Parent $TxtTitleExe.Text
    }
    if ($dlg.ShowDialog() -eq $true) {
        $TxtTitleExe.Text = $dlg.FileName
        $TxtStatus.Text = "Selected: $(Split-Path -Leaf $dlg.FileName)"
    }
})

$BtnOpenFsr.Add_Click({     Open-FolderSafe (Join-Path $binDir 'fsr') })
$BtnOpenXess.Add_Click({    Open-FolderSafe (Join-Path $binDir 'xess') })
$BtnOpenDlss.Add_Click({    Open-FolderSafe (Join-Path $binDir 'dlss') })
$BtnOpenShaders.Add_Click({ Open-FolderSafe (Join-Path $binDir 'shader-replace') })
$BtnRefreshMods.Add_Click({ Refresh-Modules; $TxtStatus.Text = 'Rescanned optional drop-in modules.' })
$BtnOpenLogs.Add_Click({    Open-FolderSafe $logsDir })
$BtnOpenData.Add_Click({    Open-FolderSafe $dataDir })

$BtnPreview.Add_Click({
    try {
        $p = Build-RunnerParams -DryRunMode
        $out = (& $runnerPs1 @p 2>&1) -join [Environment]::NewLine
        Show-DarkDialog -Heading 'VORTEX Dry-Run Launch Plan' -BodyText $out -Monospace
    } catch {
        Show-DarkDialog -Heading 'Preview Error' -BodyText $_.Exception.Message
    }
})

$BtnLaunch.Add_Click({
    $exePath = $TxtTitleExe.Text.Trim()
    if (-not $exePath -or -not (Test-Path -LiteralPath $exePath)) {
        Set-ActivePage 'Launch'
        $TxtStatus.Text = 'Select a valid Xbox Series title executable (.exe) first.'
        Show-DarkDialog -Heading 'Executable Required' -BodyText 'Select a valid Xbox Series title executable (.exe) using the Browse button before launching VORTEX.'
        return
    }
    try {
        Save-VortexConfig (Collect-UiConfig)
        $p = Build-RunnerParams
        $TxtStatus.Text = 'Launching VORTEX...'
        $win.WindowState = 'Minimized'
        $psArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$runnerPs1`"")
        foreach ($k in $p.Keys) {
            $v = $p[$k]
            if ($v -is [bool]) {
                if ($v) { $psArgs += "-$k" }
            } elseif ([string]$v -ne '') {
                $psArgs += "-$k"
                $psArgs += "`"$v`""
            }
        }
        Start-Process -FilePath 'powershell.exe' -ArgumentList $psArgs -WorkingDirectory $rootDir
        $win.Close()
    } catch {
        $win.WindowState = 'Normal'
        Show-DarkDialog -Heading 'Launch Error' -BodyText $_.Exception.Message
    }
})

function Save-WindowSnapshot {
    param([string]$FilePath)
    $win.UpdateLayout()
    $w = [int]$win.Width
    $h = [int]$win.Height
    $rootVisual = $win.Content
    $rootVisual.Measure((New-Object System.Windows.Size($w, $h)))
    $rootVisual.Arrange((New-Object System.Windows.Rect(0, 0, $w, $h)))
    $rootVisual.UpdateLayout()
    $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($w, $h, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
    $rtb.Render($rootVisual)
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
    $fs = [System.IO.File]::Open($FilePath, [System.IO.FileMode]::Create)
    try { $enc.Save($fs) } finally { $fs.Dispose() }
}

if ($ScreenshotDir) {
    New-Item -ItemType Directory -Force -Path $ScreenshotDir | Out-Null
    $win.ShowInTaskbar = $false
    $win.Left = -20000
    $win.Top = -20000
    $win.Show()
    foreach ($pg in @('Launch', 'Graphics', 'Engine', 'Modules')) {
        Set-ActivePage $pg
        Save-WindowSnapshot (Join-Path $ScreenshotDir "vortex-crimson-$($pg.ToLowerInvariant()).png")
    }
    $win.Close()
    Write-Output "SCREENSHOTS_OK dir=$ScreenshotDir"
    exit 0
}

if ($ValidateOnly) {
    foreach ($pg in @('Launch', 'Graphics', 'Engine', 'Modules')) {
        Set-ActivePage $pg
    }
    foreach ($pk in @('Auto', 'AMD-RDNA2', 'AMD-RDNA34', 'NVIDIA-RTX', 'Intel-Arc', 'Safe-8GB')) {
        Select-ComboByTag $CmbProfile $pk
        Update-Summary
        $p = Build-RunnerParams -DryRunMode
        $null = & $runnerPs1 @p
        if ($LASTEXITCODE -ne 0) { throw "UI DryRun failed for profile $pk" }
    }
    $win.Close()
    Write-Output "VALIDATE_OK theme=crimson pages=4 profiles=6 dryrun_all=ok gpu='$($hw.GpuName)' vram=$($hw.VramGb)GB ram=$($hw.RamGb)GB threads=$($hw.Threads) detected=$($hw.DetectedProfile)"
    exit 0
}

$win.Add_Closing({
    try { Save-VortexConfig (Collect-UiConfig) } catch { }
})

$null = $win.ShowDialog()
