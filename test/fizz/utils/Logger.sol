// SPDX-License-Identifier: MIT
pragma solidity >=0.6.2 <0.9.0;

library Logger {
    event LogString(string p0);

    function logString(
        string memory p0
    ) internal {
        emit LogString(p0);
    }
}
