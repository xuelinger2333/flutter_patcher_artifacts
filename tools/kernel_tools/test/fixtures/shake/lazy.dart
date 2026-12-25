int lazyValue() => _lazyHelper();

int _lazyHelper() => 42;

int deadInLazy() => 0;
