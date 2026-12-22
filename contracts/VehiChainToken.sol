// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Capped} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Capped.sol";

contract VehiChainToken is ERC20, ERC20Capped, Ownable {
    error InitialSupplyExceedsCap(
        uint256 initialSupply,
        uint256 maxSupply
    );

    constructor(
        address initialOwner,
        uint256 initialSupply,
        uint256 maxSupply
    )
        ERC20("VehiChain Token", "VHTK")
        ERC20Capped(maxSupply)
        Ownable(initialOwner)
    {
        if (initialSupply > maxSupply) {
            revert InitialSupplyExceedsCap(
                initialSupply,
                maxSupply
            );
        }

        _mint(initialOwner, initialSupply);
    }

    function mint(
        address to,
        uint256 amount
    ) external onlyOwner {
        _mint(to, amount);
    }

    function _update(
        address from,
        address to,
        uint256 value
    )
        internal
        override(ERC20, ERC20Capped)
    {
        super._update(from, to, value);
    }
}
