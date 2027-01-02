-- A sealed build of two files. No action seals one yet: this is written by hand.
INSERT INTO builds (build, id, made_by, zig, started, files, sealed, errors) VALUES (4, '2c364bab148cc29f7bbbe08888f3c4f0', 7, 2, 1798848000000, 2, 1, 0);
INSERT INTO named (build, path, text_hash) VALUES (4, 'src/a.zig', 'b79b14bd2584dd52b0f0ef042a2a4f10');
INSERT INTO named (build, path, text_hash) VALUES (4, 'src/b.zig', 'e3b0c44298fc1c149afbf4c8996fb924');
INSERT INTO files (version, path, text_hash, made_by, language, bytes, facts_hash, zig, pieces_build) VALUES (1, 'src/a.zig', 'b79b14bd2584dd52b0f0ef042a2a4f10', 7, 2, 13, '00000000000000000000000000000000', 2, 4);
INSERT INTO files (version, path, text_hash, made_by, language, bytes, facts_hash, zig, pieces_build) VALUES (2, 'src/b.zig', 'e3b0c44298fc1c149afbf4c8996fb924', 7, 2, 0, '00000000000000000000000000000000', 2, 4);
INSERT INTO facts (version, seq, kind, lifecycle, how, flags, under, start, "end", line, number, action, name, text) VALUES (1, 0, 10, 3, 0, 0, NULL, 0, 3, 1, 0, 'add_vote', 'Date', '');
