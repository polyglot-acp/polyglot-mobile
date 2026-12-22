import 'package:polyglot_core/polyglot_core.dart';

export 'package:polyglot_core/polyglot_core.dart'
    show
        HubMirrorChangeEvent,
        StreamingDeltaCoalescer,
        kDefaultStreamingCoalesceWindow;

/// Legacy mobile alias preserved for existing internal callers and tests.
typedef PdaMirrorChangeEvent = HubMirrorChangeEvent;
