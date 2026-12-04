$ErrorActionPreference = 'Stop'
$moduleRoot = $PSScriptRoot
$localizationPath = Join-Path $moduleRoot 'ru.json'
$jsonText = [System.IO.File]::ReadAllText($localizationPath, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF)
$script:Text = $jsonText | ConvertFrom-Json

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
    param([bool]$SkipWindowsUpdate = $false)
    $profile = Get-SystemProfile
    $drivers = Get-DriverRows
    if ($SkipWindowsUpdate) {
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

Export-ModuleMember -Function Invoke-SystemScan
