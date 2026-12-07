<?php
require './vendor/autoload.php';
$db = new Medoo\Medoo(['type' => 'sqlite', 'database' => ':memory:']);
$db->create('records', ['name' => 'TEXT']);
$db->insert('records', ['name' => 'OpenBSD']);
if ($db->get('records', 'name') !== 'OpenBSD') {
    exit(1);
}
