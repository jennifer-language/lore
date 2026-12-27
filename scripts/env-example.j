# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
# pragma-jennifer-version: >=0.31.0

# Print .env.example, generated from the known settings:
#   jennifer run scripts/env-example.j > .env.example
# src/config_test.j fails while the tracked copy differs.
use io;

import "../src/config.j" as config;

io.printf("%s", config.envExample());
