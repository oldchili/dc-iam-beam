install:
	forge install --no-git foundry-rs/forge-std@v1.9.7 sky-ecosystem/dss-test@10fc657288da293249651ed3f73d32381f31ee39

build:
	forge build

# Build first: local tests load the vendored contracts from out/.
test: build
	forge test

.PHONY: install build test
