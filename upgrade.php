<?php
// SPDX-License-Identifier: AGPL-3.0-or-later
// Run as www-data once the new release's code is in place. Repeats iTop's setup
// in upgrade mode with the modules and extensions the instance already has.
if (PHP_SAPI !== 'cli') {
    exit(1);
}
require_once '/app/data/public/approot.inc.php';
require_once APPROOT . 'application/utils.inc.php';
require_once APPROOT . 'setup/setuppage.class.inc.php';

$config = new Config(APPCONF . 'production/' . ITOP_CONFIG_FILE);
$installed = ModuleInstallationRepository::GetInstance()->ReadComputeInstalledModules($config);
$selection = [
    'selected_modules' => array_values(array_diff(array_keys($installed), [ROOT_MODULE, DATAMODEL_MODULE])),
    'selected_extensions' => iTopExtensionsMap::GetExtensionsMap()->GetChoicesFromDatabase($config),
];
if ($selection['selected_modules'] === [] || $selection['selected_extensions'] === false) {
    fwrite(STDERR, "Could not read the installed modules from the database. Nothing was changed.\n");
    exit(1);
}

$xml = new DOMDocument();
if (!$xml->load(APPROOT . 'setup/unattended-install/xml_setup/upgrade.xml')) {
    fwrite(STDERR, "The upstream upgrade response file is missing. Nothing was changed.\n");
    exit(1);
}
$root = $xml->documentElement;
// The upstream template lists both sections twice; keep exactly one of each.
foreach ($selection as $name => $items) {
    foreach (iterator_to_array($root->getElementsByTagName($name)) as $stale) {
        $root->removeChild($stale);
    }
    $list = $root->appendChild($xml->createElement($name));
    $list->setAttribute('type', 'array');
    foreach ($items as $item) {
        $list->appendChild($xml->createElement('item'))->appendChild($xml->createTextNode($item));
    }
}
foreach (iterator_to_array($root->getElementsByTagName('sample_data')) as $sampleData) {
    $sampleData->nodeValue = '0';
}
// Database settings come from the existing configuration, so this file holds no secrets.
$responsePath = tempnam(sys_get_temp_dir(), 'itop-upgrade-');
$xml->save($responsePath);

echo 'Upgrading iTop with ' . count($selection['selected_modules']) . " installed modules...\n";
$process = proc_open(['php8.4', '-d', 'memory_limit=1024M', 'setup/unattended-install/unattended-install.php',
    '--param-file=' . $responsePath, '--use_itop_config'],
    [0 => ['file', '/dev/null', 'r'], 1 => STDOUT, 2 => STDERR], $pipes, APPROOT);
$status = is_resource($process) ? proc_close($process) : 1;
unlink($responsePath);
exit($status === 0 ? 0 : 1);
