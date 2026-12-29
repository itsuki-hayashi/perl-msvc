param(
    [Parameter(Mandatory = $true)]
    [string]$Msi
)

$ErrorActionPreference = 'Stop'
$installer = New-Object -ComObject WindowsInstaller.Installer
$database = $installer.OpenDatabase((Resolve-Path -LiteralPath $Msi).Path, 0)

$properties = @{}
$view = $database.OpenView('SELECT `Property`,`Value` FROM `Property`')
$view.Execute()
while ($record = $view.Fetch()) {
    $properties[$record.StringData(1)] = $record.StringData(2)
}

$checkboxes = @{}
$view = $database.OpenView('SELECT `Property`,`Value` FROM `CheckBox`')
$view.Execute()
while ($record = $view.Fetch()) {
    $checkboxes[$record.StringData(1)] = $record.StringData(2)
}

$secure = ';' + $properties['SecureCustomProperties'] + ';'
foreach ($name in @('ADD_TO_PATH', 'ASSOCIATE_PL')) {
    if ($properties.ContainsKey($name)) {
        throw "$name has a default value and will appear checked without selecting its feature."
    }
    if ($checkboxes[$name] -ne '1') {
        throw "$name must set its property to 1 when checked."
    }
    if ($secure -notlike "*;$name;*") {
        throw "$name must be passed to the execute sequence as a secure property."
    }
}

Write-Output 'MSI option checkboxes have no default values and set secure properties when checked.'
