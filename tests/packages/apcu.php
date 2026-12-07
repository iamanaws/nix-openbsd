<?php
if (!apcu_add('hits', 1) || apcu_inc('hits') !== 2 || apcu_fetch('hits') !== 2) {
    exit(1);
}
