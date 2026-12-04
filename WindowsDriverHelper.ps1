$ErrorActionPreference = 'Stop'

$script:AppRoot = $PSScriptRoot
if (-not $script:AppRoot -and $ScriptRoot) { $script:AppRoot = $ScriptRoot }
if (-not $script:AppRoot) { $script:AppRoot = Split-Path -Parent ([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) }
$script:TextPath = Join-Path $script:AppRoot 'ru.json'
$jsonText = [System.IO.File]::ReadAllText($script:TextPath, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF)
$script:Text = $jsonText | ConvertFrom-Json
$script:SmokeTestMode = ($env:WDA_SMOKE_TEST -eq '1')
$script:SmokeResultPath = $env:WDA_SMOKE_RESULT
$script:CurrentScan = $null

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
$script:Pages = @{}
$script:NavButtons = @{}

function T([string]$Key) {
    $property = $script:Text.PSObject.Properties[$Key]
    if ($null -eq $property) { return $Key }
    return [string]$property.Value
}

function Get-PropertyValue($Object, [string]$Name, $Default = '') {
    if ($null -eq $Object) { return $Default }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) { return $Default }
    return $property.Value
}

function Get-VendorLink([string]$Name) {
    switch -Regex ($Name) {
        'Dell' { return 'https://www.dell.com/support/home/' }
        'HP|Hewlett.?Packard' { return 'https://support.hp.com/drivers' }
        'Lenovo' { return 'https://pcsupport.lenovo.com/' }
        'ASUS|ASUSTeK' { return 'https://www.asus.com/support/download-center/' }
        'Acer' { return 'https://www.acer.com/support/drivers-and-manuals' }
        'MSI|Micro.?Star' { return 'https://www.msi.com/support/download' }
        'NVIDIA' { return 'https://www.nvidia.com/Download/index.aspx' }
        'AMD|Advanced Micro Devices' { return 'https://www.amd.com/en/support/download/drivers.html' }
        'Intel' { return 'https://www.intel.com/content/www/us/en/download-center/home.html' }
        'Microsoft' { return 'https://www.microsoft.com/software-download/' }
        default { return 'ms-settings:windowsupdate' }
    }
}

function Get-SystemProfile {
    $computer = $null
    $os = $null
    $cpu = $null
    $disk = $null
    $gpuNames = @()
    $battery = @()
    try { $computer = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop } catch { }
    try { $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop } catch { }
    try { $cpu = Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop | Select-Object -First 1 } catch { }
    try { $disk = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'" -ErrorAction Stop | Select-Object -First 1 } catch { }
    try { $gpuNames = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop | ForEach-Object { $_.Name } | Where-Object { $_ } | Select-Object -Unique) } catch { }
    try { $battery = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction Stop) } catch { }

    $ramGB = 0.0
    if ($computer -and $computer.TotalPhysicalMemory) { $ramGB = [math]::Round(([double]$computer.TotalPhysicalMemory / 1GB), 1) }
    $freeGB = 0.0
    $totalGB = 0.0
    if ($disk) {
        if ($disk.FreeSpace) { $freeGB = [math]::Round(([double]$disk.FreeSpace / 1GB), 1) }
        if ($disk.Size) { $totalGB = [math]::Round(([double]$disk.Size / 1GB), 1) }
    }
    $coreCount = 0
    if ($cpu -and $cpu.NumberOfLogicalProcessors) { $coreCount = [int]$cpu.NumberOfLogicalProcessors }

    return [pscustomobject]@{
        ComputerName = [string](Get-PropertyValue $computer 'Name' $env:COMPUTERNAME)
        Manufacturer = [string](Get-PropertyValue $computer 'Manufacturer' '')
        Model = [string](Get-PropertyValue $computer 'Model' '')
        OS = [string](Get-PropertyValue $os 'Caption' 'Windows')
        OSVersion = [string](Get-PropertyValue $os 'Version' '')
        Build = [string](Get-PropertyValue $os 'BuildNumber' '')
        CPU = [string](Get-PropertyValue $cpu 'Name' '')
        Cores = $coreCount
        RamGB = $ramGB
        FreeGB = $freeGB
        TotalGB = $totalGB
        GPUs = $gpuNames
        HasBattery = ($battery.Count -gt 0)
    }
}

function Get-DriverRows {
    $signedDrivers = @()
    $entities = @()
    try { $signedDrivers = @(Get-CimInstance -ClassName Win32_PnPSignedDriver -ErrorAction Stop) } catch { }
    try { $entities = @(Get-CimInstance -ClassName Win32_PnPEntity -ErrorAction Stop) } catch { }

    $driverById = @{}
    foreach ($driver in $signedDrivers) {
        $id = [string](Get-PropertyValue $driver 'DeviceID' '')
        if ($id -and -not $driverById.ContainsKey($id)) { $driverById[$id] = $driver }
    }

    $rows = @()
    foreach ($device in $entities) {
        $id = [string](Get-PropertyValue $device 'PNPDeviceID' '')
        if (-not $id) { continue }
        $codeValue = Get-PropertyValue $device 'ConfigManagerErrorCode' 0
        $code = 0
        try { $code = [int]$codeValue } catch { }
        if ($code -eq 45) { continue }

        $driver = $null
        if ($driverById.ContainsKey($id)) { $driver = $driverById[$id] }
        $state = 'ok'
        $stateLabel = T('StatusInstalled')
        if ($code -eq 28 -or $null -eq $driver) {
            $state = 'missing'
            $stateLabel = T('StatusMissing')
        } elseif ($code -ne 0) {
            $state = 'issue'
            $stateLabel = (T('StatusIssue') -f $code)
        }

        $name = [string](Get-PropertyValue $device 'Name' '')
        if (-not $name) { $name = $id }
        $provider = [string](Get-PropertyValue $driver 'DriverProviderName' '')
        if (-not $provider) { $provider = [string](Get-PropertyValue $device 'Manufacturer' '') }
        $version = [string](Get-PropertyValue $driver 'DriverVersion' (T('UnknownValue')))
        $date = Get-PropertyValue $driver 'DriverDate' $null
        $dateText = T('UnknownValue')
        if ($date) {
            try { $dateText = ([datetime]$date).ToString('yyyy-MM-dd') } catch { }
        }
        $class = [string](Get-PropertyValue $device 'PNPClass' '')
        if (-not $class) { $class = [string](Get-PropertyValue $driver 'DeviceClass' '') }
        if (-not $class) { $class = T('UnknownValue') }
        $rows += [pscustomobject]@{
            Name = $name
            DeviceId = $id
            Provider = $provider
            Version = $version
            Date = $dateText
            Class = $class
            State = $state
            StateLabel = $stateLabel
            ErrorCode = $code
            TargetUrl = Get-VendorLink ($provider + ' ' + $name)
        }
    }
    return ,$rows
}

function Get-AvailableDriverUpdates {
    $updates = @()
    $errorText = ''
    try {
        $session = New-Object -ComObject Microsoft.Update.Session
        $searcher = $session.CreateUpdateSearcher()
        $result = $searcher.Search("IsInstalled=0 and Type='Driver' and IsHidden=0")
        for ($index = 0; $index -lt $result.Updates.Count; $index++) {
            $update = $result.Updates.Item($index)
            $title = T('UnknownValue')
            $target = ''
            $description = ''
            try { $title = [string]$update.Title } catch { }
            try { $target = [string]$update.SupportUrl } catch { }
            try { $description = [string]$update.Description } catch { }
            if (-not $target -or $target -notmatch '^https?://') { $target = 'ms-settings:windowsupdate' }
            if ($description.Length -gt 500) { $description = $description.Substring(0, 497) + '...' }
            $updates += [pscustomobject]@{
                Title = $title
                Description = $description
                TargetUrl = $target
            }
        }
    } catch {
        $errorText = $_.Exception.Message
    }
    return [pscustomobject]@{ Items = $updates; Error = $errorText }
}

function Invoke-SystemScan {
    $profile = Get-SystemProfile
    $drivers = Get-DriverRows
    if ($script:SmokeTestMode) {
        $driverUpdates = [pscustomobject]@{ Items = @(); Error = '' }
    } else {
        $driverUpdates = Get-AvailableDriverUpdates
    }
    return [pscustomobject]@{
        Profile = $profile
        Drivers = $drivers
        Updates = $driverUpdates.Items
        UpdateError = $driverUpdates.Error
        ScannedAt = Get-Date
    }
}

function New-Panel([System.Drawing.Color]$Color) {
    $panel = New-Object System.Windows.Forms.Panel
    $panel.BackColor = $Color
    return $panel
}

function New-Label([string]$Value, [int]$Size = 10, [System.Drawing.Color]$Color = [System.Drawing.Color]::White) {
    $label = New-Object System.Windows.Forms.Label
    $label.Text = $Value
    $label.ForeColor = $Color
    $label.Font = New-Object System.Drawing.Font('Segoe UI', $Size, [System.Drawing.FontStyle]::Regular)
    $label.AutoSize = $true
    return $label
}

function New-Button([string]$Value, [int]$Width = 150) {
    $button = New-Object System.Windows.Forms.Button
    $button.Text = $Value
    $button.Width = $Width
    $button.Height = 38
    $button.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $button.FlatAppearance.BorderSize = 0
    $button.BackColor = [System.Drawing.Color]::FromArgb(53, 171, 143)
    $button.ForeColor = [System.Drawing.Color]::FromArgb(10, 20, 18)
    $button.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9)
    $button.Cursor = [System.Windows.Forms.Cursors]::Hand
    return $button
}

function Set-Page([string]$Key) {
    foreach ($name in $script:Pages.Keys) { $script:Pages[$name].Visible = ($name -eq $Key) }
    foreach ($name in $script:NavButtons.Keys) {
        $selected = ($name -eq $Key)
        $script:NavButtons[$name].BackColor = if ($selected) { [System.Drawing.Color]::FromArgb(37, 54, 53) } else { [System.Drawing.Color]::FromArgb(21, 24, 31) }
        $script:NavButtons[$name].ForeColor = if ($selected) { [System.Drawing.Color]::FromArgb(121, 230, 195) } else { [System.Drawing.Color]::FromArgb(196, 202, 212) }
    }
}

function Open-Target([string]$Target) {
    if (-not $Target) { return }
    try { Start-Process -FilePath $Target } catch {
        [System.Windows.Forms.MessageBox]::Show((T('OpenLinkFailed')), (T('AppTitle')), [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
    }
}

function New-SummaryCard([string]$Caption, [string]$Value) {
    $card = New-Panel ([System.Drawing.Color]::FromArgb(26, 30, 39))
    $card.Size = New-Object System.Drawing.Size(220, 106)
    $card.Margin = New-Object System.Windows.Forms.Padding(0, 0, 14, 0)
    $captionLabel = New-Label $Caption 9 ([System.Drawing.Color]::FromArgb(157, 166, 180))
    $captionLabel.Location = New-Object System.Drawing.Point(16, 14)
    $valueLabel = New-Label $Value 23 ([System.Drawing.Color]::FromArgb(243, 246, 250))
    $valueLabel.Location = New-Object System.Drawing.Point(16, 43)
    $card.Controls.Add($captionLabel)
    $card.Controls.Add($valueLabel)
    $card.Tag = $valueLabel
    return $card
}

function Set-DriverDetail {
    if ($driversList.SelectedItems.Count -eq 0) {
        $driverDetail.Text = T('SelectDriver')
        $openDriverButton.Enabled = $false
        return
    }
    $item = $driversList.SelectedItems[0].Tag
    $driverDetail.Text = (T('DriverDetailFormat') -f $item.Name, $item.StateLabel, $item.Provider, $item.Version, $item.Date, $item.DeviceId)
    $openDriverButton.Enabled = $true
}

function Refresh-DriverList {
    $driversList.BeginUpdate()
    $driversList.Items.Clear()
    if ($null -ne $script:CurrentScan) {
        $filter = $filterBox.SelectedIndex
        foreach ($driver in $script:CurrentScan.Drivers) {
            if ($filter -eq 1 -and $driver.State -eq 'ok') { continue }
            if ($filter -eq 2 -and $driver.State -ne 'ok') { continue }
            $item = New-Object System.Windows.Forms.ListViewItem([string]$driver.Name)
            [void]$item.SubItems.Add([string]$driver.Class)
            [void]$item.SubItems.Add([string]$driver.Provider)
            [void]$item.SubItems.Add([string]$driver.Version)
            [void]$item.SubItems.Add([string]$driver.StateLabel)
            $item.Tag = $driver
            if ($driver.State -eq 'missing') { $item.ForeColor = [System.Drawing.Color]::FromArgb(255, 169, 113) }
            elseif ($driver.State -eq 'issue') { $item.ForeColor = [System.Drawing.Color]::FromArgb(255, 205, 112) }
            else { $item.ForeColor = [System.Drawing.Color]::FromArgb(221, 226, 234) }
            [void]$driversList.Items.Add($item)
        }
    }
    $driversList.EndUpdate()
    Set-DriverDetail
}

function Refresh-UpdateList {
    $updatesList.BeginUpdate()
    $updatesList.Items.Clear()
    if ($null -ne $script:CurrentScan) {
        foreach ($update in $script:CurrentScan.Updates) {
            $item = New-Object System.Windows.Forms.ListViewItem([string]$update.Title)
            [void]$item.SubItems.Add((T('AvailableInWindowsUpdate')))
            $item.Tag = $update
            [void]$updatesList.Items.Add($item)
        }
    }
    $updatesList.EndUpdate()
    Set-UpdateDetail
}

function Set-UpdateDetail {
    if ($updatesList.SelectedItems.Count -eq 0) {
        if ($null -ne $script:CurrentScan -and $script:CurrentScan.UpdateError) {
            $updateDetail.Text = (T('UpdateSearchError') -f $script:CurrentScan.UpdateError)
        } elseif ($null -ne $script:CurrentScan -and $script:CurrentScan.Updates.Count -eq 0) {
            $updateDetail.Text = T('NoUpdates')
        } else {
            $updateDetail.Text = T('SelectUpdate')
        }
        $openUpdateButton.Enabled = $false
        return
    }
    $item = $updatesList.SelectedItems[0].Tag
    $description = $item.Description
    if (-not $description) { $description = T('NoDescription') }
    $updateDetail.Text = (T('UpdateDetailFormat') -f $item.Title, $description)
    $openUpdateButton.Enabled = $true
}

function Get-Recommendations($Profile) {
    $recommendations = @()
    if ($Profile.RamGB -gt 0 -and $Profile.RamGB -le 8) {
        $recommendations += [pscustomobject]@{ Title = T('RecMemoryTitle'); Body = (T('RecMemoryBody') -f $Profile.RamGB); Target = 'ms-settings:startupapps'; Button = T('RecStartupButton') }
        $recommendations += [pscustomobject]@{ Title = T('RecVisualTitle'); Body = T('RecVisualBody'); Target = 'ms-settings:easeofaccess-visualeffects'; Button = T('RecVisualButton') }
    }
    if ($Profile.TotalGB -gt 0 -and $Profile.FreeGB -lt [math]::Max(20, $Profile.TotalGB * 0.12)) {
        $recommendations += [pscustomobject]@{ Title = T('RecStorageTitle'); Body = (T('RecStorageBody') -f $Profile.FreeGB); Target = 'ms-settings:storagepolicies'; Button = T('RecStorageButton') }
    }
    if ($Profile.HasBattery) {
        $recommendations += [pscustomobject]@{ Title = T('RecPowerLaptopTitle'); Body = T('RecPowerLaptopBody'); Target = 'ms-settings:powersleep'; Button = T('RecPowerButton') }
    } else {
        $recommendations += [pscustomobject]@{ Title = T('RecPowerDesktopTitle'); Body = T('RecPowerDesktopBody'); Target = 'ms-settings:powersleep'; Button = T('RecPowerButton') }
    }
    if (($Profile.GPUs -join ' ') -match 'NVIDIA|AMD|Radeon|GeForce') {
        $recommendations += [pscustomobject]@{ Title = T('RecGpuTitle'); Body = T('RecGpuBody'); Target = 'ms-settings:display-advancedgraphics'; Button = T('RecGpuButton') }
    }
    $recommendations += [pscustomobject]@{ Title = T('RecUpdateTitle'); Body = T('RecUpdateBody'); Target = 'ms-settings:windowsupdate'; Button = T('RecUpdateButton') }
    $recommendations += [pscustomobject]@{ Title = T('RecSecurityTitle'); Body = T('RecSecurityBody'); Target = 'ms-settings:windowsdefender'; Button = T('RecSecurityButton') }
    return ,$recommendations
}

function Show-Recommendations($Profile) {
    $recommendationsFlow.Controls.Clear()
    if ($null -eq $Profile) { return }
    foreach ($recommendation in (Get-Recommendations $Profile)) {
        $card = New-Panel ([System.Drawing.Color]::FromArgb(26, 30, 39))
        $card.Width = [math]::Max(530, $recommendationsFlow.ClientSize.Width - 28)
        $card.Height = 126
        $card.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 12)
        $card.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
        $titleLabel = New-Label $recommendation.Title 11 ([System.Drawing.Color]::FromArgb(241, 245, 249))
        $titleLabel.Location = New-Object System.Drawing.Point(18, 14)
        $bodyLabel = New-Label $recommendation.Body 9 ([System.Drawing.Color]::FromArgb(167, 176, 190))
        $bodyLabel.Location = New-Object System.Drawing.Point(18, 43)
        $bodyLabel.MaximumSize = New-Object System.Drawing.Size(($card.Width - 230), 0)
        $bodyLabel.AutoSize = $true
        $action = New-Button $recommendation.Button 178
        $action.Location = New-Object System.Drawing.Point(($card.Width - 198), 42)
        $target = [string]$recommendation.Target
        $action.add_Click({ Open-Target $target }.GetNewClosure())
        $card.Controls.Add($titleLabel)
        $card.Controls.Add($bodyLabel)
        $card.Controls.Add($action)
        [void]$recommendationsFlow.Controls.Add($card)
    }
}

$bg = [System.Drawing.Color]::FromArgb(16, 18, 23)
$sidebarColor = [System.Drawing.Color]::FromArgb(21, 24, 31)
$muted = [System.Drawing.Color]::FromArgb(153, 163, 178)
$form = New-Object System.Windows.Forms.Form
$form.Text = T('AppTitle')
$form.Size = New-Object System.Drawing.Size(1160, 760)
$form.MinimumSize = New-Object System.Drawing.Size(920, 640)
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
$form.BackColor = $bg
$form.ForeColor = [System.Drawing.Color]::White
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9)

$sidebar = New-Panel $sidebarColor
$sidebar.Dock = [System.Windows.Forms.DockStyle]::Left
$sidebar.Width = 220
$form.Controls.Add($sidebar)

$brand = New-Label (T('AppTitle')) 15 ([System.Drawing.Color]::FromArgb(233, 239, 245))
$brand.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 14)
$brand.Location = New-Object System.Drawing.Point(20, 24)
$sidebar.Controls.Add($brand)
$brandSub = New-Label (T('BrandSubtitle')) 8 $muted
$brandSub.Location = New-Object System.Drawing.Point(21, 57)
$sidebar.Controls.Add($brandSub)

$navItems = @(
    @{ Key = 'overview'; Text = T('NavOverview') },
    @{ Key = 'drivers'; Text = T('NavDrivers') },
    @{ Key = 'updates'; Text = T('NavUpdates') },
    @{ Key = 'recommendations'; Text = T('NavRecommendations') }
)
$navY = 112
foreach ($nav in $navItems) {
    $button = New-Object System.Windows.Forms.Button
    $button.Text = $nav.Text
    $button.Tag = $nav.Key
    $button.Location = New-Object System.Drawing.Point(12, $navY)
    $button.Size = New-Object System.Drawing.Size(196, 43)
    $button.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $button.Padding = New-Object System.Windows.Forms.Padding(12, 0, 0, 0)
    $button.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $button.FlatAppearance.BorderSize = 0
    $button.BackColor = $sidebarColor
    $button.ForeColor = [System.Drawing.Color]::FromArgb(196, 202, 212)
    $button.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $button.Cursor = [System.Windows.Forms.Cursors]::Hand
    $key = [string]$nav.Key
    $button.add_Click({ Set-Page $key }.GetNewClosure())
    $sidebar.Controls.Add($button)
    $script:NavButtons[$key] = $button
    $navY += 50
}

$statusLabel = New-Label (T('Ready')) 8 $muted
$statusLabel.Location = New-Object System.Drawing.Point(20, 660)
$statusLabel.Anchor = [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Bottom
$sidebar.Controls.Add($statusLabel)

$content = New-Panel $bg
$content.Dock = [System.Windows.Forms.DockStyle]::Fill
$form.Controls.Add($content)
$content.SendToBack()

$header = New-Panel $bg
$header.Dock = [System.Windows.Forms.DockStyle]::Top
$header.Height = 82
$content.Controls.Add($header)
$headerTitle = New-Label (T('OverviewTitle')) 18 ([System.Drawing.Color]::FromArgb(243, 246, 250))
$headerTitle.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 17)
$headerTitle.Location = New-Object System.Drawing.Point(26, 17)
$header.Controls.Add($headerTitle)
$headerSubtitle = New-Label (T('OverviewSubtitle')) 9 $muted
$headerSubtitle.Location = New-Object System.Drawing.Point(28, 50)
$header.Controls.Add($headerSubtitle)
$scanButton = New-Button (T('ScanButton')) 150
$scanButton.Location = New-Object System.Drawing.Point(0, 21)
$scanButton.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Right
$header.Controls.Add($scanButton)
$header.add_Resize({ $scanButton.Left = $header.ClientSize.Width - $scanButton.Width - 24 }.GetNewClosure())
$scanButton.Left = $header.ClientSize.Width - $scanButton.Width - 24

$pageHost = New-Panel $bg
$pageHost.Dock = [System.Windows.Forms.DockStyle]::Fill
$content.Controls.Add($pageHost)
$pageHost.BringToFront()
$header.BringToFront()

$overviewPage = New-Panel $bg
$overviewPage.Dock = [System.Windows.Forms.DockStyle]::Fill
$pageHost.Controls.Add($overviewPage)
$cardsPanel = New-Panel $bg
$cardsPanel.Dock = [System.Windows.Forms.DockStyle]::Top
$cardsPanel.Height = 125
$overviewPage.Controls.Add($cardsPanel)
$devicesCard = New-SummaryCard (T('ScannedDevices')) (T('DashValue'))
$devicesCard.Location = New-Object System.Drawing.Point(26, 10)
$attentionCard = New-SummaryCard (T('NeedsAttention')) (T('DashValue'))
$attentionCard.Location = New-Object System.Drawing.Point(260, 10)
$updatesCard = New-SummaryCard (T('AvailableUpdates')) (T('DashValue'))
$updatesCard.Location = New-Object System.Drawing.Point(494, 10)
$cardsPanel.Controls.AddRange(@($devicesCard, $attentionCard, $updatesCard))

$systemPanel = New-Panel ([System.Drawing.Color]::FromArgb(26, 30, 39))
$systemPanel.Dock = [System.Windows.Forms.DockStyle]::Top
$systemPanel.Height = 190
$systemPanel.Margin = New-Object System.Windows.Forms.Padding(26, 0, 26, 0)
$overviewPage.Controls.Add($systemPanel)
$systemTitle = New-Label (T('SystemInformation')) 12 ([System.Drawing.Color]::FromArgb(238, 243, 248))
$systemTitle.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 11)
$systemTitle.Location = New-Object System.Drawing.Point(18, 15)
$systemPanel.Controls.Add($systemTitle)
$systemInfo = New-Label (T('SystemWaiting')) 9 $muted
$systemInfo.Location = New-Object System.Drawing.Point(18, 49)
$systemInfo.MaximumSize = New-Object System.Drawing.Size(760, 0)
$systemInfo.AutoSize = $true
$systemPanel.Controls.Add($systemInfo)

$methodNote = New-Label (T('DriverMethodNote')) 9 ([System.Drawing.Color]::FromArgb(154, 165, 181))
$methodNote.Dock = [System.Windows.Forms.DockStyle]::Fill
$methodNote.Padding = New-Object System.Windows.Forms.Padding(28, 18, 28, 0)
$methodNote.AutoSize = $false
$methodNote.MaximumSize = New-Object System.Drawing.Size(900, 0)
$overviewPage.Controls.Add($methodNote)
$systemPanel.BringToFront()
$cardsPanel.BringToFront()

$driversPage = New-Panel $bg
$driversPage.Dock = [System.Windows.Forms.DockStyle]::Fill
$pageHost.Controls.Add($driversPage)
$driverToolbar = New-Panel $bg
$driverToolbar.Dock = [System.Windows.Forms.DockStyle]::Top
$driverToolbar.Height = 54
$driversPage.Controls.Add($driverToolbar)
$filterCaption = New-Label (T('FilterLabel')) 9 $muted
$filterCaption.Location = New-Object System.Drawing.Point(26, 16)
$driverToolbar.Controls.Add($filterCaption)
$filterBox = New-Object System.Windows.Forms.ComboBox
$filterBox.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$filterBox.Location = New-Object System.Drawing.Point(100, 11)
$filterBox.Width = 190
$filterBox.BackColor = [System.Drawing.Color]::FromArgb(31, 36, 46)
$filterBox.ForeColor = [System.Drawing.Color]::White
[void]$filterBox.Items.Add((T('FilterAll')))
[void]$filterBox.Items.Add((T('FilterProblems')))
[void]$filterBox.Items.Add((T('FilterInstalled')))
$filterBox.SelectedIndex = 0
$driverToolbar.Controls.Add($filterBox)

$driversList = New-Object System.Windows.Forms.ListView
$driversList.View = [System.Windows.Forms.View]::Details
$driversList.FullRowSelect = $true
$driversList.GridLines = $true
$driversList.HideSelection = $false
$driversList.MultiSelect = $false
$driversList.BackColor = [System.Drawing.Color]::FromArgb(23, 27, 35)
$driversList.ForeColor = [System.Drawing.Color]::FromArgb(221, 226, 234)
$driversList.BorderStyle = [System.Windows.Forms.BorderStyle]::None
$driversList.Dock = [System.Windows.Forms.DockStyle]::Fill
[void]$driversList.Columns.Add((T('ColumnDevice')), 285)
[void]$driversList.Columns.Add((T('ColumnClass')), 115)
[void]$driversList.Columns.Add((T('ColumnProvider')), 160)
[void]$driversList.Columns.Add((T('ColumnVersion')), 125)
[void]$driversList.Columns.Add((T('ColumnStatus')), 180)
$driversPage.Controls.Add($driversList)
$driverBottom = New-Panel ([System.Drawing.Color]::FromArgb(21, 24, 31))
$driverBottom.Dock = [System.Windows.Forms.DockStyle]::Bottom
$driverBottom.Height = 110
$driversPage.Controls.Add($driverBottom)
$driverDetail = New-Label (T('SelectDriver')) 9 $muted
$driverDetail.Location = New-Object System.Drawing.Point(18, 14)
$driverDetail.MaximumSize = New-Object System.Drawing.Size(650, 0)
$driverDetail.AutoSize = $true
$driverBottom.Controls.Add($driverDetail)
$openDriverButton = New-Button (T('OpenDriverLink')) 168
$openDriverButton.Location = New-Object System.Drawing.Point(0, 34)
$openDriverButton.Anchor = [System.Windows.Forms.AnchorStyles]::Right -bor [System.Windows.Forms.AnchorStyles]::Top
$openDriverButton.Enabled = $false
$driverBottom.Controls.Add($openDriverButton)
$driverBottom.add_Resize({ $openDriverButton.Left = $driverBottom.ClientSize.Width - $openDriverButton.Width - 18 }.GetNewClosure())
$openDriverButton.Left = $driverBottom.ClientSize.Width - $openDriverButton.Width - 18
$driversList.add_SelectedIndexChanged({ Set-DriverDetail }.GetNewClosure())
$filterBox.add_SelectedIndexChanged({ Refresh-DriverList }.GetNewClosure())
$openDriverButton.add_Click({
    if ($driversList.SelectedItems.Count -gt 0) { Open-Target ([string]$driversList.SelectedItems[0].Tag.TargetUrl) }
}.GetNewClosure())

$updatesPage = New-Panel $bg
$updatesPage.Dock = [System.Windows.Forms.DockStyle]::Fill
$pageHost.Controls.Add($updatesPage)
$updatesIntro = New-Label (T('UpdatesHelp')) 9 $muted
$updatesIntro.Dock = [System.Windows.Forms.DockStyle]::Top
$updatesIntro.Height = 48
$updatesIntro.Padding = New-Object System.Windows.Forms.Padding(26, 14, 20, 0)
$updatesPage.Controls.Add($updatesIntro)
$updatesList = New-Object System.Windows.Forms.ListView
$updatesList.View = [System.Windows.Forms.View]::Details
$updatesList.FullRowSelect = $true
$updatesList.GridLines = $true
$updatesList.HideSelection = $false
$updatesList.MultiSelect = $false
$updatesList.BackColor = [System.Drawing.Color]::FromArgb(23, 27, 35)
$updatesList.ForeColor = [System.Drawing.Color]::FromArgb(221, 226, 234)
$updatesList.BorderStyle = [System.Windows.Forms.BorderStyle]::None
$updatesList.Dock = [System.Windows.Forms.DockStyle]::Fill
[void]$updatesList.Columns.Add((T('ColumnUpdate')), 610)
[void]$updatesList.Columns.Add((T('ColumnSource')), 220)
$updatesPage.Controls.Add($updatesList)
$updateBottom = New-Panel ([System.Drawing.Color]::FromArgb(21, 24, 31))
$updateBottom.Dock = [System.Windows.Forms.DockStyle]::Bottom
$updateBottom.Height = 142
$updatesPage.Controls.Add($updateBottom)
$updateDetail = New-Label (T('SelectUpdate')) 9 $muted
$updateDetail.Location = New-Object System.Drawing.Point(18, 12)
$updateDetail.MaximumSize = New-Object System.Drawing.Size(680, 0)
$updateDetail.AutoSize = $true
$updateBottom.Controls.Add($updateDetail)
$openUpdateButton = New-Button (T('OpenUpdateLink')) 168
$openUpdateButton.Location = New-Object System.Drawing.Point(0, 83)
$openUpdateButton.Anchor = [System.Windows.Forms.AnchorStyles]::Right -bor [System.Windows.Forms.AnchorStyles]::Top
$openUpdateButton.Enabled = $false
$updateBottom.Controls.Add($openUpdateButton)
$updateBottom.add_Resize({ $openUpdateButton.Left = $updateBottom.ClientSize.Width - $openUpdateButton.Width - 18 }.GetNewClosure())
$openUpdateButton.Left = $updateBottom.ClientSize.Width - $openUpdateButton.Width - 18
$updatesList.add_SelectedIndexChanged({ Set-UpdateDetail }.GetNewClosure())
$openUpdateButton.add_Click({
    if ($updatesList.SelectedItems.Count -gt 0) { Open-Target ([string]$updatesList.SelectedItems[0].Tag.TargetUrl) }
}.GetNewClosure())

$recommendationsPage = New-Panel $bg
$recommendationsPage.Dock = [System.Windows.Forms.DockStyle]::Fill
$pageHost.Controls.Add($recommendationsPage)
$recommendationsIntro = New-Label (T('RecommendationsHelp')) 9 $muted
$recommendationsIntro.Dock = [System.Windows.Forms.DockStyle]::Top
$recommendationsIntro.Height = 48
$recommendationsIntro.Padding = New-Object System.Windows.Forms.Padding(26, 14, 20, 0)
$recommendationsPage.Controls.Add($recommendationsIntro)
$recommendationsFlow = New-Object System.Windows.Forms.FlowLayoutPanel
$recommendationsFlow.Dock = [System.Windows.Forms.DockStyle]::Fill
$recommendationsFlow.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
$recommendationsFlow.WrapContents = $false
$recommendationsFlow.AutoScroll = $true
$recommendationsFlow.Padding = New-Object System.Windows.Forms.Padding(22, 8, 22, 18)
$recommendationsFlow.BackColor = $bg
$recommendationsPage.Controls.Add($recommendationsFlow)
$recommendationsIntro.BringToFront()

$script:Pages['overview'] = $overviewPage
$script:Pages['drivers'] = $driversPage
$script:Pages['updates'] = $updatesPage
$script:Pages['recommendations'] = $recommendationsPage
Set-Page 'overview'

function Complete-SystemScan($ScanResult) {
    $script:CurrentScan = $ScanResult
    $drivers = @($script:CurrentScan.Drivers)
    $attentionCount = @($drivers | Where-Object { $_.State -ne 'ok' }).Count
    $deviceValue = [string]$drivers.Count
    $attentionValue = [string]$attentionCount
    $updateCount = @($script:CurrentScan.Updates).Count
    $updatesValue = [string]$updateCount
    $devicesCard.Tag.Text = $deviceValue
    $attentionCard.Tag.Text = $attentionValue
    $updatesCard.Tag.Text = $updatesValue
    $profile = $script:CurrentScan.Profile
    $computerModel = (($profile.Manufacturer + ' ' + $profile.Model).Trim())
    if (-not $computerModel) { $computerModel = $profile.ComputerName }
    $gpuText = if ($profile.GPUs.Count -gt 0) { $profile.GPUs -join ', ' } else { T('UnknownValue') }
    $ramText = if ($profile.RamGB -gt 0) { (T('RamFormat') -f $profile.RamGB) } else { T('UnknownValue') }
    $diskText = if ($profile.TotalGB -gt 0) { (T('DiskFormat') -f $profile.FreeGB, $profile.TotalGB) } else { T('UnknownValue') }
    $systemInfo.Text = (T('SystemInfoFormat') -f $computerModel, $profile.OS, $profile.Build, $profile.CPU, $profile.Cores, $ramText, $gpuText, $diskText)
    if ($script:CurrentScan.UpdateError) {
        $statusLabel.Text = T('ReadyWithUpdateWarning')
    } else {
        $statusLabel.Text = (T('LastScanFormat') -f $script:CurrentScan.ScannedAt.ToString('HH:mm'))
    }
    Refresh-DriverList
    Refresh-UpdateList
    Show-Recommendations $profile
    if ($script:SmokeTestMode -and $script:SmokeResultPath) {
        [System.IO.File]::WriteAllText($script:SmokeResultPath, 'OK')
        $form.Close()
    }
}

function Start-SystemScan {
    if ($script:ScanAsyncResult -and -not $script:ScanAsyncResult.IsCompleted) { return }
    $scanButton.Enabled = $false
    $statusLabel.Text = T('Working')
    try {
        $script:ScanRunspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
        $script:ScanRunspace.ApartmentState = [System.Threading.ApartmentState]::MTA
        $script:ScanRunspace.Open()
        $script:ScanPowerShell = [System.Management.Automation.PowerShell]::Create()
        $script:ScanPowerShell.Runspace = $script:ScanRunspace
        $modulePath = Join-Path $script:AppRoot 'DriverScan.psm1'
        $script:ScanPowerShell.AddScript('param($ModulePath, $SkipWindowsUpdate); Import-Module -Name $ModulePath -Force; Invoke-SystemScan -SkipWindowsUpdate:$SkipWindowsUpdate') | Out-Null
        $script:ScanPowerShell.AddArgument($modulePath) | Out-Null
        $script:ScanPowerShell.AddArgument([bool]$script:SmokeTestMode) | Out-Null
        $script:ScanAsyncResult = $script:ScanPowerShell.BeginInvoke()
        $script:ScanTimer.Start()
    } catch {
        $scanButton.Enabled = $true
        $statusLabel.Text = T('ScanFailed')
        if ($script:SmokeTestMode -and $script:SmokeResultPath) {
            [System.IO.File]::WriteAllText($script:SmokeResultPath, ('ERROR: ' + $_.Exception.ToString()))
            $form.Close()
        } else {
            [System.Windows.Forms.MessageBox]::Show($_.Exception.ToString(), (T('AppTitle')), [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        }
    }
}

$script:ScanRunspace = $null
$script:ScanPowerShell = $null
$script:ScanAsyncResult = $null
$script:ScanTimer = New-Object System.Windows.Forms.Timer
$script:ScanTimer.Interval = 250
$script:ScanTimer.add_Tick({
    if (-not $script:ScanAsyncResult -or -not $script:ScanAsyncResult.IsCompleted) { return }
    $script:ScanTimer.Stop()
    try {
        $scanOutput = @($script:ScanPowerShell.EndInvoke($script:ScanAsyncResult))
        if ($script:ScanPowerShell.HadErrors) { throw $script:ScanPowerShell.Streams.Error[0] }
        if ($scanOutput.Count -eq 0) { throw 'The scan returned no result.' }
        Complete-SystemScan $scanOutput[0]
    } catch {
        $scanButton.Enabled = $true
        $statusLabel.Text = T('ScanFailed')
        if ($script:SmokeTestMode -and $script:SmokeResultPath) {
            [System.IO.File]::WriteAllText($script:SmokeResultPath, ('ERROR: ' + $_.Exception.ToString()))
            $form.Close()
        } else {
            [System.Windows.Forms.MessageBox]::Show($_.Exception.ToString(), (T('AppTitle')), [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        }
    } finally {
        if ($script:ScanPowerShell) { $script:ScanPowerShell.Dispose() }
        if ($script:ScanRunspace) { $script:ScanRunspace.Close(); $script:ScanRunspace.Dispose() }
        $script:ScanPowerShell = $null
        $script:ScanRunspace = $null
        $script:ScanAsyncResult = $null
    }
}.GetNewClosure())

$scanButton.add_Click({ Start-SystemScan }.GetNewClosure())
$form.add_Shown({ Start-SystemScan }.GetNewClosure())
$form.add_FormClosed({
    $script:ScanTimer.Stop()
    if ($script:ScanPowerShell) {
        if ($script:ScanAsyncResult -and -not $script:ScanAsyncResult.IsCompleted) { $script:ScanPowerShell.Stop() }
        $script:ScanPowerShell.Dispose()
        $script:ScanPowerShell = $null
    }
    if ($script:ScanRunspace) {
        $script:ScanRunspace.Close()
        $script:ScanRunspace.Dispose()
        $script:ScanRunspace = $null
    }
    $script:ScanAsyncResult = $null
}.GetNewClosure())

[void]$form.ShowDialog()
